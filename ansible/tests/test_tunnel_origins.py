"""A route's certificate is looked at before the route or its hostname moves (TUNNEL-ORIGIN-CERT): roles/cloudflare_tunnel's
files/origins.py against real TLS servers on this machine's loopback, with certificates made here, and which routes
files/tunnel_state.py says to look at. No instance is reached, and no play is run."""
import contextlib
import hashlib
import json
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

import yaml

from tests.test_tunnel_maintenance import APP, ROLE, ROOT, SHOP, TUNNEL, WWW, Instance, flat, route, script, tasks, templated

HOST = "shop.example.net"
INSTANCES = {"web-1": "web-1-vm.example.net", "web-2": "web-2-vm.example.net"}
# cloudflared's own, by SHA-256: tlsconfig/cloudflare_ca.go at the version the role pins.
PINNED = "2026.12.2"
AUTHORITIES = ["aa63697a22764b67b2134ce14cb5690ea336940b93986113f49545917832d80d", "d3c7e85c91707fc0a12abc5d88266747aa4fa8e7b162f633ffb3c9d989947620",
               "9a1ac2b4be15f9f27eee20a734cba4e9898f61001b3bd7c84b69b56a3e25a2b9"]
CA = """
[ca]
default_ca = one
[one]
dir = .
database = index
new_certs_dir = .
rand_serial = yes
default_md = sha256
policy = any
unique_subject = no
copy_extensions = none
[any]
commonName = optional
"""


class Authority:
    """A certificate authority of the test's own, and what it signs."""

    def __init__(self, folder, name="root", signer=None):
        self.folder, self.name, self.signer = folder, name, signer
        self.serial = 0
        if signer:
            self.pem, self.key = signer.sign(name, "basicConstraints=critical,CA:TRUE")
        else:
            self.pem, self.key = folder / f"{name}.pem", folder / f"{name}.key"
            self.openssl("req", "-x509", *self.new_key(self.key), "-out", self.pem, "-subj", f"/CN={name}", "-days", "30", "-addext", "keyUsage=critical,keyCertSign")

    def new_key(self, path):
        return ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes", "-keyout", path]

    def openssl(self, *words):
        subprocess.run(["openssl", *map(str, words)], cwd=self.folder, check=True, capture_output=True, timeout=60)

    def sign(self, name, extensions=f"subjectAltName=DNS:{HOST}", start="20250101000000Z", end="20490101000000Z", subject=None):
        """(the certificate's file, its key's)."""
        self.serial += 1
        stem = self.folder / f"{self.name}-{name}-{self.serial}"
        pem, key, request, config, extra = (stem.with_name(stem.name + end_) for end_ in (".pem", ".key", ".csr", ".cnf", ".ext"))
        config.write_text(CA)
        extra.write_text(extensions + "\n")
        (self.folder / "index").write_text("")
        self.openssl("req", "-new", *self.new_key(key), "-out", request, "-subj", f"/CN={subject or name}")
        self.openssl("ca", "-batch", "-notext", "-config", config, "-cert", self.pem, "-keyfile", self.key, "-in", request, "-out", pem, "-extfile", extra, "-startdate", start, "-enddate", end)
        return pem, key


@contextlib.contextmanager
def server(answer):
    """A server on loopback that gives each connection to answer. Yields its port."""
    with socket.create_server(("127.0.0.1", 0)) as listening:
        def serve():
            while True:
                try:
                    connection, _ = listening.accept()
                except OSError:
                    return
                with connection, contextlib.suppress(OSError):
                    connection.settimeout(5)
                    answer(connection)
        threading.Thread(target=serve, daemon=True).start()
        try:
            yield listening.getsockname()[1]
        finally:
            listening.shutdown(socket.SHUT_RDWR)


def https(certificate, key, chain=(), asked=None, **settings):
    """What answers with this certificate, and those after it. asked: called with the name it is asked for."""
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    whole = key.with_suffix(".chain")
    whole.write_text("".join(path.read_text() for path in (certificate, *chain)))
    context.load_cert_chain(whole, key)
    context.sni_callback = lambda _socket, name, _context: asked(name) if asked else None
    for name, value in settings.items():
        setattr(context, name, value)

    def answer(connection):
        with context.wrap_socket(connection, server_side=True) as talking:
            talking.recv(1)
    answer.context = context
    return answer


class CertificateTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.folder = Path(tempfile.mkdtemp())
        cls.addClassCleanup(shutil.rmtree, cls.folder)
        cls.root = Authority(cls.folder)

    def setUp(self):
        self.origins = script("origins")
        self.trusted = Path(tempfile.mkdtemp(dir=self.folder))
        self.origins.BUNDLE, self.origins.FOLDER = str(self.trusted / "bundle.crt"), str(self.trusted / "certs")
        (self.trusted / "certs").mkdir()
        (self.trusted / "bundle.crt").write_text(self.root.pem.read_text())
        self.origins.PAUSE = 0
        self.tries = self.origins.TRIES

    def found(self, answer, hostname=HOST):
        with server(answer) as port:
            return self.at(port, hostname)

    def at(self, port, hostname=HOST):
        found = self.origins.problems([{**route(hostname, "web-1", port), "origin": "127.0.0.1"}], self.tries)
        if found:
            self.assertEqual(found, [{"hostname": hostname, "vm": "web-1", "port": port, "problem": found[0]["problem"]}])
        return found[0]["problem"] if found else None

    def test_one_that_covers_the_hostname_is_taken_and_was_asked_for_by_that_name(self):
        asked = []
        self.assertIsNone(self.found(https(*self.root.sign("exact"), asked=asked.append)))
        self.assertEqual(asked, [HOST])
        self.assertIsNone(self.found(https(*self.root.sign("wildcard", "subjectAltName=DNS:*.example.net"))))

    def test_one_for_the_apps_internal_name_alone_is_the_outage_it_was(self):
        self.assertEqual(self.found(https(*self.root.sign("internal", "subjectAltName=DNS:web-1-vm.example.net"))), "name")
        self.assertEqual(self.found(https(*self.root.sign("deeper", "subjectAltName=DNS:*.example.net")), "a.shop.example.net"), "name")

    def test_the_common_name_never_counts(self):
        self.assertEqual(self.found(https(*self.root.sign("common", "basicConstraints=CA:FALSE", subject=HOST))), "name")

    def test_its_dates(self):
        self.assertEqual(self.found(https(*self.root.sign("old", start="20200101000000Z", end="20210101000000Z"))), "expired")
        self.assertEqual(self.found(https(*self.root.sign("new", start="20480101000000Z"))), "early")

    def test_who_signed_it(self):
        other = Authority(self.folder, "other")
        self.assertEqual(self.found(https(*other.sign("app"))), "untrusted")
        self.assertEqual(self.found(https(other.pem, other.key)), "untrusted")  # its own
        self.assertEqual(self.found(https(*self.root.sign("client", f"subjectAltName=DNS:{HOST}\nextendedKeyUsage=clientAuth"))), "untrusted")

        between = Authority(self.folder, "between", signer=self.root)
        app = between.sign("app")
        self.assertEqual(self.found(https(*app)), "untrusted")  # without the one between
        self.assertIsNone(self.found(https(*app, chain=[between.pem])))
        # Go takes any certificate in the folder as it is, by whatever name, and passes over what is none.
        (self.trusted / "certs/note.txt").write_text("not a certificate")
        (self.trusted / "certs/between").write_text(between.pem.read_text())
        self.assertIsNone(self.found(https(*app)))
        self.origins.BUNDLE = "/nonexistent"
        self.assertIsNone(self.found(https(*app)))

    def test_cloudflares_own_authorities_count_without_the_systems(self):
        origin = Authority(self.folder, "origin")
        self.assertEqual(self.found(https(*origin.sign("app"))), "untrusted")
        self.origins.CLOUDFLARE = origin.pem.read_text()
        self.assertIsNone(self.found(https(*origin.sign("app"))))

    def test_those_are_the_ones_in_the_cloudflared_that_the_role_pins(self):
        pems = [part + ssl.PEM_FOOTER for part in self.origins.CLOUDFLARE.split(ssl.PEM_FOOTER)[:-1]]
        self.assertEqual([hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem.strip())).hexdigest() for pem in pems], AUTHORITIES)
        # A new version: read its tlsconfig/ and ingress/origin_service.go again, then change what origins.py says.
        self.assertIn(f"({PINNED};", self.origins.__doc__)
        self.assertIn(f'cloudflare_tunnel_version: "{PINNED}"', (ROLE / "defaults/main.yml").read_text())

    def test_what_isnt_tls(self):
        def plain(connection):
            connection.recv(4096)
            connection.sendall(b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
        self.assertEqual(self.found(plain), "not_tls")
        self.assertEqual(self.found(lambda connection: connection.sendall(b"SSH-2.0-OpenSSH_10.0\r\n") or connection.recv(4096)), "not_tls")

    def test_an_app_that_ends_the_handshake(self):
        for alert in (ssl.ALERT_DESCRIPTION_UNRECOGNIZED_NAME, ssl.ALERT_DESCRIPTION_INTERNAL_ERROR):
            self.assertEqual(self.found(https(*self.root.sign("app"), asked=lambda _name, alert=alert: alert)), "refused")
        old = https(*self.root.sign("app"), maximum_version=ssl.TLSVersion.TLSv1_2)
        old.context.set_ciphers("ECDHE-ECDSA-AES128-SHA256")  # which Go doesn't offer
        self.assertEqual(self.found(old), "refused")

    def test_nothing_answers(self):
        with socket.create_server(("127.0.0.1", 0)) as gone:
            port = gone.getsockname()[1]
        self.assertEqual(self.at(port), "silent")
        self.assertEqual(self.found(lambda connection: None), "silent")  # as a published port whose container is down
        self.assertEqual(self.origins.problems([{**APP, "origin": "web-1.invalid"}])[0]["problem"], "silent")

    def test_one_that_says_nothing_is_waited_for_no_longer_than_cloudflared_would(self):
        self.assertEqual(self.origins.HANDSHAKE, 10)
        self.origins.HANDSHAKE, self.tries = 0.3, 1
        self.assertEqual(self.found(lambda connection: connection.recv(4096) and connection.recv(4096)), "silent")

        def drips(connection):
            connection.recv(4096)
            for byte in b"\x16\x03\x03\x40\x00" + b"\x02" * 40:
                connection.sendall(bytes([byte]))
                threading.Event().wait(0.1)
        began = time.monotonic()
        self.assertEqual(self.found(drips), "silent")
        self.assertLess(time.monotonic() - began, 3)

    def test_an_app_that_is_down_for_a_moment_is_asked_again(self):
        answers = [lambda connection: None, lambda connection: None, https(*self.root.sign("app"))]
        self.assertIsNone(self.found(lambda connection: answers.pop(0)(connection)))
        answers = [lambda connection: None] * 5 + [https(*self.root.sign("app"))]
        self.tries = 6  # after a new rule, whose alias OPNsense may take longer to know
        self.assertIsNone(self.found(lambda connection: answers.pop(0)(connection)))
        answers = [https(*self.root.sign("app", "subjectAltName=DNS:other.example.net")), https(*self.root.sign("app"))]
        self.assertEqual(self.found(lambda connection: answers.pop(0)(connection)), "name")  # an answer is an answer

    def test_it_says_which_hostname_had_a_route(self):
        with mock.patch.object(self.origins, "look", return_value="name"):
            self.assertEqual([p.get("had") for p in self.origins.problems([{**APP, "had": True}, {**SHOP, "had": False}])], [True, None])

    def test_nothing_of_what_the_app_sent_is_printed(self):
        names = "subjectAltName=" + ",".join(f"DNS:n{n}.{'x' * 50}.example.org" for n in range(3000))
        bad = https(*self.root.sign("<script>alert", "subjectAltName=DNS:evil.example.org"))
        big = https(*self.root.sign("big", names))
        with server(bad) as one, server(big) as two:
            routes = [{**route(HOST, "web-1", port), "origin": "127.0.0.1"} for port in (one, two)]
            ran = subprocess.run([sys.executable, str(ROLE / "files/origins.py"), json.dumps(routes), "1"], capture_output=True, text=True, timeout=120, check=True)
        self.assertEqual(ran.stderr, "")
        self.assertEqual(set(json.loads(ran.stdout)), {"problems"})
        self.assertEqual([sorted(found) for found in json.loads(ran.stdout)["problems"]], [["hostname", "port", "problem", "vm"]] * 2)
        self.assertNotRegex(ran.stdout, "script|example.org|xxx")

    def test_one_it_cant_look_at_is_said_and_stops_no_other(self):
        with mock.patch.object(self.origins, "look", side_effect=lambda given, _trusted: None if given is APP else {}["x"]):
            self.assertEqual(self.origins.problems([APP, SHOP]), [{"hostname": HOST, "vm": "web-2", "port": 443, "problem": "unknown"}])


class WhichRoutesTest(unittest.TestCase):
    def setUp(self):
        self.instance = Instance(self)
        self.state = self.instance.state

    def check(self, routes, copy=None, **given):
        """The hostnames to look at, as the role asks before it applies these."""
        found = self.state.plan({"tunnel": TUNNEL, "routes": routes, "copy": copy, "renamed": self.instance.renamed, **given})
        return [r["hostname"] for r in found["check"]]

    def test_a_new_or_changed_https_route_and_no_other(self):
        self.instance.services([APP, WWW])
        self.assertEqual(self.check([APP, WWW]), [])
        self.assertEqual(self.check([APP, WWW, SHOP]), [HOST])
        self.assertEqual(self.check([APP]), [])
        for changed in ({"port": 8443}, {"vm": "web-2", "origin": "web-2-vm.example.net"}):
            self.assertEqual(self.check([{**APP, **changed}, WWW]), ["app.example.net"])
        self.assertEqual(self.check([{**APP, "scheme": "http"}, WWW]), [])
        self.assertEqual(self.check([APP, {**WWW, "scheme": "https"}]), ["www.example.net"])

    def test_one_that_was_stopped_is_looked_at_again_the_next_time(self):
        self.instance.services([APP])
        self.assertEqual(self.check([APP, SHOP]), [HOST])
        self.assertEqual(self.check([APP, SHOP]), [HOST])  # nothing was written
        self.instance.services([APP, SHOP])
        self.assertEqual(self.check([APP, SHOP]), [])

    def test_a_renamed_instance_is_the_same_app(self):
        self.instance.services([APP])
        self.instance.renamed = [{"at": "2026-12-20T00:00:00.000000Z", "from": "web-1", "to": "shop-1"}]
        self.assertEqual(self.check([{**APP, "vm": "shop-1", "origin": "shop-1-vm.example.net"}]), [])

    def test_without_a_record_the_configuration_says_what_was_served_and_a_rebuilt_instance_nothing(self):
        self.assertEqual(self.check([APP, SHOP]), [])
        self.instance.services([APP])
        Path(self.state.state_path()).unlink()
        self.assertEqual(self.check([APP, SHOP]), [HOST])
        self.assertEqual(self.check([{**APP, "port": 8443}]), ["app.example.net"])

    def test_a_tunnel_that_the_change_installs_has_only_new_routes(self):
        self.assertEqual(self.check([APP, WWW, SHOP], new=True), ["app.example.net", HOST])
        self.instance.services([APP])
        self.assertEqual(self.check([APP, SHOP], new=True), [HOST])  # tried again after it was installed

    def test_one_held_back_stays_as_it_was_and_is_new_again_the_next_time(self):
        """As when the route that is removed isn't the one in trouble, or two are."""
        self.instance.services([APP, WWW])
        moved = {**APP, "port": 8443}
        given = {"tunnel": TUNNEL, "routes": [moved, SHOP], "copy": None, "renamed": [], "held": ["app.example.net", HOST], "instances": INSTANCES}
        self.state.apply(given)
        self.assertEqual(self.instance.file["routes"], [APP])
        self.assertIn("web-1-vm.example.net:443", self.instance.config)
        self.assertNotIn(HOST, self.instance.config)
        self.assertEqual([r["had"] for r in self.state.plan({**given, "held": []})["check"]], [True, False])
        self.assertEqual(self.check([moved, SHOP]), ["app.example.net", HOST])
        self.assertTrue(self.state.plan({**given, "held": []})["changed"])  # and is said to differ from main
        self.state.apply({**given, "held": []})
        self.assertEqual(self.instance.file["routes"], [moved, SHOP])

    def test_one_held_back_goes_to_its_instances_own_address_or_nowhere(self):
        """A later instance may take the name that the route had."""
        self.instance.services([APP, SHOP])
        gone = {"tunnel": TUNNEL, "routes": [{**APP, "vm": "web-2", "port": 8443}, SHOP], "copy": None, "renamed": [], "held": ["app.example.net"]}
        self.assertEqual([r["had"] for r in self.state.plan({**gone, "held": [], "instances": {"web-2": "web-2-vm.example.net"}})["check"]], [False])
        self.state.apply({**gone, "instances": {"web-2": "web-2-vm.example.net"}})
        self.assertEqual(self.instance.file["routes"], [SHOP])
        self.assertNotIn("app.example.net", self.instance.config)

    def test_one_held_back_goes_to_its_instances_new_name_after_a_rename(self):
        self.instance.services([APP, SHOP])
        self.instance.renamed = [{"at": "2026-12-20T00:00:00.000000Z", "from": "web-1", "to": "app-1"}]
        named = {"vm": "app-1", "origin": "app-1-vm.example.net"}
        self.state.apply({"tunnel": TUNNEL, "routes": [{**APP, "vm": "web-2", "origin": "web-2-vm.example.net"}, SHOP], "copy": None, "renamed": self.instance.renamed, "held": ["app.example.net"],
                          "instances": {named["vm"]: named["origin"], "web-1": "another-web-1.example.net"}})
        self.assertIn("https://app-1-vm.example.net:443", self.instance.config)
        self.assertNotIn("web-1-vm", self.instance.config)

    def test_a_rebuilt_instance_is_told_what_was_served_by_what_the_console_read(self):
        served = lambda *routes: [{key: r[key] for key in ("hostname", "vm", "port", "scheme")} for r in routes]
        moved = {**APP, "port": 8443}
        self.assertEqual(self.check([moved, SHOP, WWW], before=served(APP, SHOP)), ["app.example.net"])
        self.assertEqual(self.check([APP, SHOP], before=served(APP)), [HOST])
        self.assertEqual(self.check([APP, SHOP], before=[]), ["app.example.net", HOST])
        self.assertEqual([self.state.plan({"tunnel": TUNNEL, "routes": [APP], **given})["rebuilt"] for given in ({"before": []}, {"before": None}, {"before": [], "new": True})], [True, False, False])
        self.assertEqual(self.check([APP, SHOP], before=served(APP, SHOP), new=True), ["app.example.net", HOST])  # another tunnel's
        self.state.apply({"tunnel": TUNNEL, "routes": [moved, SHOP], "copy": None, "renamed": [], "before": served(APP), "held": ["app.example.net", HOST], "instances": INSTANCES})
        self.assertEqual(self.instance.file["routes"], [APP])  # it goes on where it did
        self.assertEqual(self.check([APP], before=[]), [])  # with a record, that is what counts
        self.assertIs(self.state.plan({"tunnel": TUNNEL, "routes": [APP], "before": []})["rebuilt"], False)

    def test_a_rebuilt_instance_keeps_what_nobody_looked_at_in_maintenance(self):
        self.instance.page = True
        self.state.apply({"tunnel": TUNNEL, "routes": [APP, SHOP], "copy": ["web-2"], "renamed": [], "before": [{k: APP[k] for k in ("hostname", "vm", "port", "scheme")}]})
        self.assertEqual(self.instance.file["unchecked"], [HOST])

    def test_it_says_which_routes_are_served_for_the_consoles_read(self):
        self.assertEqual(self.state.routes(), {"routes": None})
        self.instance.services([APP])
        self.assertEqual(self.state.routes(), {"routes": [{"hostname": "app.example.net", "vm": "web-1", "port": 443, "scheme": "https"}], "unchecked": [], "renamed": ""})
        Path(self.state.state_path()).write_text("{")
        self.assertEqual(self.state.routes(), {"routes": None})

    def test_one_in_maintenance_isnt_looked_at_until_it_comes_back(self):
        self.instance.services([APP])
        self.instance.page = True
        self.assertEqual(self.check([APP, SHOP], copy=["web-2"]), [])
        self.instance.services([APP, SHOP], copy=["web-2"])
        self.assertEqual(self.instance.file["unchecked"], [HOST])
        look = lambda turn, app="web-2": [r["hostname"] for r in self.state.look({"app": app, "turn": turn, "renamed": []})["check"]]
        self.assertEqual((look("off"), look("on")), ([HOST], []))
        self.instance.services([APP, SHOP], copy=["web-2"])  # an ordinary run since keeps it
        self.assertEqual(look("off"), [HOST])
        self.assertEqual(self.instance.turn("web-2", "off"), "switched")
        self.assertNotIn("unchecked", self.instance.file)
        self.instance.turn("web-2", "on")
        self.assertEqual(look("off"), [])  # it served before
        self.instance.turn("web-1", "on")
        self.assertEqual(look("off", "web-1"), [])

    def test_a_route_that_went_or_left_the_instance_in_maintenance_isnt_kept(self):
        self.instance.page = True
        self.instance.services([APP], copy=[])
        self.instance.services([APP, SHOP], copy=["web-2"])
        self.assertEqual(self.check([APP, {**SHOP, "vm": "web-1"}]), [HOST])
        self.instance.services([APP, {**SHOP, "scheme": "http"}])
        self.assertNotIn("unchecked", self.instance.file)


class PlaysTest(unittest.TestCase):
    ORIGINS = "Look at the certificates of new and changed routes"

    def test_the_role_looks_after_it_compared_and_before_anything_of_the_tunnel_changes(self):
        role = list(flat(tasks("roles/cloudflare_tunnel/tasks/main.yml")))
        names = [t.get("name") for t in role]
        self.assertEqual(names[names.index(self.ORIGINS) - 1], "Compare the routes and the configuration with what is on the instance")
        self.assertLess(names.index(self.ORIGINS), names.index("Write the routes, and cloudflared's configuration from them"))
        look = role[names.index(self.ORIGINS)]
        given = {"cloudflare_tunnel_plan": {"stdout": json.dumps({"check": [APP]})}}
        self.assertEqual(templated(look["vars"]["cloudflare_tunnel_check"], **given), [APP])
        for check, applies, there in (([APP], True, True), ([], True, False), ([APP], False, False)):
            given = {"cloudflare_tunnel_plan": {"stdout": json.dumps({"check": check})}, "ansible_check_mode": not applies}
            self.assertIs(all(templated("{{ " + when + " }}", **given) for when in look["when"] if "skipped" not in when), there)

    def test_a_run_that_holds_back_goes_on_with_the_rest(self):
        role = list(flat(tasks("roles/cloudflare_tunnel/tasks/main.yml")))
        look, hold = (next(t for t in role if t["name"].startswith(name)) for name in (self.ORIGINS, "Hold back"))
        self.assertGreater(role.index(hold), role.index(look))
        for given in (True, False):
            for rebuilt in (True, False):
                both = {"cloudflare_tunnel_hold": given, "cloudflare_tunnel_rebuilt": rebuilt}
                self.assertIs(templated(look["vars"]["cloudflare_tunnel_check_only"], **both), given or rebuilt)
                self.assertIs(templated("{{ " + hold["when"][0] + " }}", **both), given or rebuilt)
        problems = [{"hostname": HOST, "problem": "name"}, {"hostname": "app.example.net", "problem": "silent"}, {"hostname": "www.example.net", "problem": "unknown"}]
        found = {"cloudflare_tunnel_origins": {"stdout": json.dumps({"problems": problems})}}
        held = lambda rebuilt: templated(hold["ansible.builtin.set_fact"]["cloudflare_tunnel_held"], **found, cloudflare_tunnel_rebuilt=rebuilt)
        self.assertEqual((held(False), held(True)), ([HOST, "app.example.net", "www.example.net"], [HOST]))  # served since the last read, perhaps
        rebuilt = yaml.safe_load((ROLE / "vars/main.yml").read_text())["cloudflare_tunnel_rebuilt"]
        self.assertEqual([templated(rebuilt, **({} if out is None else {"cloudflare_tunnel_plan": {"stdout": out}})) for out in ('{"rebuilt": true}', '{"rebuilt": false}', "", None)], [True, False, False, False])
        write = next(t for t in role if t["name"].startswith("Write the routes"))
        given = write["vars"]["cloudflare_tunnel_given"]
        self.assertEqual(templated(given["held"], cloudflare_tunnel_held=[HOST]), [HOST])
        hosts = {"web-1-vm.example.net": {"instance_name": "web-1"}, "web-2-vm.example.net": {"instance_name": "web-2"}}
        instances = templated(yaml.safe_load((ROLE / "vars/main.yml").read_text())["cloudflare_tunnel_instances"], groups={"all": list(hosts)}, hostvars=hosts)
        self.assertEqual(instances, INSTANCES)
        self.assertEqual(templated(given["instances"], cloudflare_tunnel_instances=instances), INSTANCES)

    def test_it_stops_on_any_problem_but_where_it_is_only_asked(self):
        _run, say, stop = tasks("roles/cloudflare_tunnel/tasks/origins.yml")
        problem = {"problems": [{"hostname": HOST, "vm": "web-2", "port": 443, "problem": "name"}]}
        found = {"cloudflare_tunnel_origins": {"stdout": json.dumps(problem)}}
        self.assertEqual(json.loads(templated(say["ansible.builtin.debug"]["msg"], **found, cloudflare_tunnel_rebuilt=True).removeprefix("OP_WORKS_ORIGINS ")), {**problem, "rebuilt": True})
        self.assertIs(templated("{{ " + stop["ansible.builtin.assert"]["that"] + " }}", **found), False)
        self.assertIs(templated("{{ " + stop["when"] + " }}"), True)
        self.assertIs(templated("{{ " + stop["when"] + " }}", cloudflare_tunnel_check_only=True), False)
        ask = tasks("tunnel_origins.yml")[-1]
        self.assertIs(templated(ask["vars"]["cloudflare_tunnel_rebuilt"], tunnel_origins_plan={"stdout": '{"rebuilt": true}'}), True)
        self.assertEqual((ask["vars"]["cloudflare_tunnel_check_only"], ask["ansible.builtin.include_role"]["tasks_from"]), (True, "origins"))

    def test_each_task_of_the_question_runs_in_a_check_and_changes_nothing(self):
        for path in ("tunnel_origins.yml", "roles/cloudflare_tunnel/tasks/origins.yml"):
            for task in tasks(path):
                if "ansible.builtin.script" in task:
                    self.assertEqual((task["check_mode"], task["changed_when"]), (False, False), task["name"])

    def test_turning_maintenance_off_stays_on_the_page_when_the_app_isnt_ready(self):
        play = list(flat(tasks("maintenance.yml")))
        names = [t["name"] for t in play]
        look = names.index("Look at the certificates of the routes that nobody has looked at yet")
        self.assertLess(look, names.index("Change the one name, and restart cloudflared if its configuration changed"))
        note = next(t for t in play if t["name"] == "Note that it stays on the page")["ansible.builtin.set_fact"]["maintenance_stopped"]
        last = next(t for t in play if t["name"] == "Note that it stopped")["ansible.builtin.set_fact"]["maintenance_stopped"]
        self.assertEqual(templated(last, maintenance_stopped=templated(note), ansible_failed_result={"msg": "Nothing was switched."}), {"outcome": "origin"})
        self.assertEqual(templated(last, ansible_failed_result={"msg": "x"}), {"outcome": "put_back", "why": "x"})
        self.assertTrue((ROOT / "maintenance.yml").read_text().index("when: maintenance_found.check | length > 0"))


if __name__ == "__main__":
    unittest.main()
