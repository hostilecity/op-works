"""Maintenance mode on the tunnel's instance (INSTANCE-MAINTENANCE, MAINTENANCE-JSON): roles/cloudflare_tunnel's files/tunnel_state.py, which keeps
who is in maintenance and renders cloudflared's configuration, the maintenance page's server, and the plays around them.

The instance is a stand-in: a folder of its own for /etc/cloudflared, a clock, a systemd and a cloudflared that has
loaded whatever its configuration was when it last started. That is what visitors get, and what every claim is held
against. Nothing here touches this machine."""
import base64
import errno
import http.client
import importlib.util
import itertools
import json
import os
import shlex
import shutil
import socket
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

import yaml
from ansible.parsing.dataloader import DataLoader
from ansible.plugins.loader import init_plugin_loader
from ansible.template import Templar, trust_as_template

init_plugin_loader()
ROOT = Path(__file__).resolve().parent.parent
ROLE = ROOT / "roles/cloudflare_tunnel"
TUNNEL = "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10"


def script(name):
    spec = importlib.util.spec_from_file_location(name, ROLE / "files" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# What the role's template wrote before there was maintenance (config.yml.j2 at 401f095b), which it must still write.
BEFORE = """\
# Managed by Ansible (roles/cloudflare_tunnel) from the routes in the services file on main. Don't edit by hand.
tunnel: {{ cloudflare_tunnel_id }}
# Handed to the service by systemd (LoadCredential), from {{ cloudflare_tunnel_dir }}/credentials.json.
credentials-file: /run/credentials/cloudflared.service/tunnel.json
no-autoupdate: true
ingress:
{% for route in cloudflare_tunnel_routes | sort(attribute='hostname') %}
  - hostname: {{ route.hostname }}
    service: {{ route.scheme }}://{{ route.origin }}:{{ route.port }}
{% if route.scheme == 'https' %}
    originRequest:
      originServerName: {{ route.hostname }}
{% endif %}
{% endfor %}
  - service: http_status:404
"""


def before(routes):
    variables = {"cloudflare_tunnel_id": TUNNEL, "cloudflare_tunnel_dir": "/etc/cloudflared", "cloudflare_tunnel_routes": routes}
    return Templar(loader=DataLoader(), variables=variables).template(trust_as_template(BEFORE))


def route(hostname, vm, port=443, scheme="https"):
    return {"hostname": hostname, "vm": vm, "port": port, "scheme": scheme, "origin": f"{vm}-vm.example.net"}


APP = route("app.example.net", "web-1")
WWW = route("www.example.net", "web-1", 8080, "http")
SHOP = route("shop.example.net", "web-2")
ROUTES = [WWW, APP, SHOP]


PAGE_TYPE = "text/html; charset=utf-8"


def sent(answer):
    """(code, body) as the playbook gives it."""
    return {"code": answer[0], "body": base64.b64encode(answer[1].encode()).decode()}


class Killed(BaseException):
    """The worker's connection gone: nothing of the script goes on."""


def renames(*pairs, at=1):
    """The console's list: each (old name, new name), in order."""
    return [{"at": f"2026-12-22T14:00:{at + n:02}.000000Z", "from": old, "to": new} for n, (old, new) in enumerate(pairs)]


class Instance:
    """The tunnel's instance. steps: what the script did to it, in order; kill_after: the step it doesn't live past."""

    def __init__(self, test):
        self.state = script("tunnel_state")
        self.folder = Path(tempfile.mkdtemp())
        test.addCleanup(shutil.rmtree, self.folder)
        self.state.DIR = str(self.folder)
        self.now = 1_000_000.0
        self.since = None  # when cloudflared started
        self.serves = None  # the configuration it started with
        self.page = False  # whether the page's unit runs
        self.page_starts = True
        self.connects = lambda text: True
        self.valid = lambda text: True
        self.steps = []
        self.kill_after = None
        self.renamed = []  # the console's renames
        clock = mock.Mock()
        clock.time.side_effect = lambda: self.now
        clock.sleep.side_effect = self.pass_time
        self.state.time = clock
        self.real_replace = self.state.replace
        self.state.replace = self.replace
        self.state.sh = self.sh
        self.state.fetch = self.fetch
        self.state.PAGE = str(ROLE / "files/maintenance.html")
        self.answers = Path(tempfile.mkdtemp()) / "op-works-maintenance/answers.json"  # its own folder, which the script makes
        test.addCleanup(shutil.rmtree, self.answers.parent.parent)
        self.state.ANSWERS = str(self.answers)
        self.server = script("maintenance_page")
        for patched in (mock.patch.object(os, "fchown"),):
            patched.start()
            test.addCleanup(patched.stop)

    def pass_time(self, seconds):
        self.now += seconds

    def did(self, step):
        self.steps.append(step)
        if self.kill_after is not None and len(self.steps) > self.kill_after:
            raise Killed(step)

    def replace(self, path, text, mode, group=None):
        name = os.path.basename(path)
        self.real_replace(path, text, mode, group)
        os.utime(path, (self.now, self.now))
        self.did({"op-works.json": "file", "config.yml": "configuration"}.get(name, name))

    def sh(self, argv, timeout=150):
        done = lambda code=0, out="", err="": subprocess.CompletedProcess(argv, code, out, err)
        if argv[:2] == ["systemctl", "show"]:
            return done(0, f"ActiveState={'active' if self.since else 'inactive'}\nActiveEnterTimestamp=@{int(self.since or 0)}\n")
        if argv[:2] == ["systemctl", "restart"]:
            self.restart()
            self.did("restart")
            return done()
        if argv[0] == "cloudflared":
            text = Path(argv[3]).read_text()
            return done() if self.valid(text) else done(1, "", "Validating rules: bad rule")
        raise AssertionError(argv)

    def restart(self):
        """By the script, by systemd or by a reboot: cloudflared loads what is there."""
        self.now += 0.2
        self.since = self.now
        self.serves = self.config

    def fetch(self, url, hostname=None):
        if url == self.state.READY_URL:
            return (200, b"", None) if self.serves is not None and self.connects(self.serves) else (503, b"", None)
        own = self.server.own_answer(str(self.answers), {"host": [hostname or "127.0.0.1:20250"]})
        return ((*own, "application/json") if own else (503, Path(self.state.PAGE).read_bytes(), PAGE_TYPE)) if self.page else None

    def visitors(self):
        """What each hostname's visitors get: (code, body), "page", or "app", by what cloudflared has loaded."""
        found = {}
        for hostname in (r["hostname"] for r in self.file["routes"]):
            code, body, kind = self.fetch(self.state.PAGE_URL + "/", hostname) or (None, b"nothing", None)
            found[hostname] = "app" if hostname not in self.on_page() else "page" if kind == PAGE_TYPE else (code, body.decode())
        return found

    def breaks_page(self):
        """It stops, and doesn't start again."""
        self.page = self.page_starts = False

    @property
    def config(self):
        return self.state.read_config()

    @property
    def file(self):
        return self.state.load()

    def on_page(self):
        """The hostnames whose visitors get the page: what cloudflared has loaded, not what is written."""
        return self.state.on_the_page(self.serves)

    # A services run, as the role makes it: plan, the page, apply, a restart when it is stale.
    # laptop: with neither the console's copy nor its renames.
    def services(self, routes=None, copy=None, laptop=False, answers=None):
        given = {"tunnel": TUNNEL, "routes": ROUTES if routes is None else routes, "copy": None if laptop else copy, "renamed": None if laptop else self.renamed,
                 "answers": None if laptop else {name: sent(answer) for name, answer in (answers or {}).items()}}
        planned = self.state.plan(given)
        self.page = self.page or (planned["page"] and self.page_starts)
        self.state.apply(given)
        if not self.state.loaded():
            self.restart()
        self.page = self.page and planned["page"]
        return planned

    def check(self, routes=None, copy=None):
        return self.state.plan({"tunnel": TUNNEL, "routes": ROUTES if routes is None else routes, "copy": copy, "renamed": self.renamed})["changed"] or not self.state.loaded()

    # A maintenance run, as maintenance.yml makes it.
    def turn(self, app, turn, answer=None):
        given = {"app": app, "turn": turn, "renamed": self.renamed, "answer": answer and sent(answer)}
        try:
            found = self.state.look(given)
            if "outcome" in found:
                return found["outcome"]
            self.page = self.page or (found["page"] and self.page_starts)
            if found["page"] and not self.page and turn == "on":
                return "put_back"
            found = self.state.turn(given)
        except self.state.Stop as stop:
            found = {"outcome": stop.outcome}
        now = self.state.read()
        if not now["names"] and now["matches"] and now["loaded"]:
            self.page = False
        return found["outcome"]

    def killed(self, after, app, turn, answer=None):
        """Whether the run got as far as being killed there."""
        self.steps, self.kill_after = [], after
        try:
            self.turn(app, turn, answer)
            return False
        except Killed:
            return True
        finally:
            self.kill_after = None

    def claims(self, app):
        """What the console may say of app from a read: on, off, or None when it isn't known."""
        now = self.state.read()
        if not (now["matches"] and now["loaded"] and now["ready"]):
            return None
        return ("on" if now["page"] else None) if app in now["names"] else "off"


HOSTS = {"app.example.net", "www.example.net"}


class ConfigurationTest(unittest.TestCase):
    def setUp(self):
        self.on = Instance(self)

    def test_without_maintenance_it_is_byte_for_byte_what_the_role_wrote_before(self):
        for routes in ([], [APP], ROUTES, [route("b.example.net", "b"), route("a-b.example.net", "a", 80, "http"), route("a.b.example.net", "a")]):
            with self.subTest(routes=[r["hostname"] for r in routes]):
                self.assertEqual(self.on.state.render({"tunnel": TUNNEL, "routes": routes, "maintenance": []}), before(routes))
                self.on.services(routes)
                self.assertEqual(self.on.config, before(routes))

    def test_an_installed_tunnel_gets_its_record_without_a_new_configuration_or_a_restart(self):
        self.on.real_replace(str(self.on.folder / "config.yml"), before(ROUTES), 0o640)
        os.utime(self.on.folder / "config.yml", (self.on.now, self.on.now))
        self.on.pass_time(2)
        self.on.restart()
        since = self.on.since
        self.on.services()
        self.assertEqual((self.on.steps, self.on.since), (["file"], since))
        self.assertEqual(self.on.file["maintenance"], [])
        self.assertFalse(self.on.check())

    def test_in_maintenance_only_its_own_routes_go_to_the_page(self):
        self.on.services()
        self.assertEqual(self.on.turn("web-1", "on"), "switched")
        found = yaml.safe_load(self.on.config)["ingress"]
        page = {"service": "http://127.0.0.1:20250"}
        self.assertEqual(found, [{"hostname": "app.example.net", **page},
                                 {"hostname": "shop.example.net", "service": "https://web-2-vm.example.net:443", "originRequest": {"originServerName": "shop.example.net"}},
                                 {"hostname": "www.example.net", **page}, {"service": "http_status:404"}])

    def test_the_files_are_roots_and_replaced_whole(self):
        self.on.services()
        self.assertEqual((self.on.folder / "op-works.json").stat().st_mode & 0o777, 0o600)
        self.assertEqual((self.on.folder / "config.yml").stat().st_mode & 0o777, 0o640)
        self.on.turn("web-1", "on")
        self.assertEqual(sorted(p.name for p in self.on.folder.iterdir()), ["config.yml", "op-works.json"])


class ServicesRunTest(unittest.TestCase):
    """Nothing but a maintenance run adds or removes a name, with the one exception of a first route."""

    def setUp(self):
        self.on = Instance(self)
        self.on.services()
        self.assertEqual(self.on.turn("web-1", "on"), "switched")

    def test_keeps_who_is_in_maintenance_whatever_the_console_says(self):
        more = [*ROUTES, route("new.example.net", "web-1")]
        for copy in (None, [], ["web-1"], ["web-2"], ["web-1", "web-2"]):  # a laptop, a restored database, and any other
            for routes in (ROUTES, more):
                with self.subTest(copy=copy, routes=len(routes)):
                    self.on.services(routes, copy=copy)
                    self.assertEqual(self.on.file["maintenance"], ["web-1"])
                    self.assertEqual(self.on.on_page(), {r["hostname"] for r in routes if r["vm"] == "web-1"})
                    self.assertFalse(self.on.check(routes, copy=copy))

    def test_never_turns_it_on_from_the_console_either(self):
        self.on.turn("web-1", "off")
        for copy in (["web-1"], ["web-1", "web-2"]):
            self.on.services([*ROUTES, route("new.example.net", "web-1")], copy=copy)
            self.assertEqual((self.on.file["maintenance"], self.on.on_page()), ([], set()))

    def test_a_first_route_to_an_instance_in_maintenance_never_shows_the_app(self):
        first = route("api.example.net", "web-3")
        seen = []
        real = self.on.restart
        self.on.restart = lambda: (real(), seen.append(self.on.on_page()))
        self.on.services([*ROUTES, first], copy=["web-3"])
        self.assertEqual(self.on.file["maintenance"], ["web-1", "web-3"])
        self.assertTrue(seen and all("api.example.net" in hosts for hosts in seen))
        # And without the console's copy, or for one that isn't in maintenance, it is an ordinary route.
        self.on.services([*ROUTES, first, route("one.example.net", "web-4")], copy=["web-3"])
        self.assertEqual(self.on.file["maintenance"], ["web-1", "web-3"])

    def test_removed_and_installed_again_with_the_same_hostname_it_starts_with_the_app(self):
        self.assertEqual(self.on.on_page(), HOSTS)
        for path in REMOVED:  # what cloudflare_tunnel_remove.yml deletes of cloudflared's folder
            if Path(path).parent == Path("/etc/cloudflared"):
                (self.on.folder / Path(path).name).unlink(missing_ok=True)
        self.assertEqual(list(self.on.folder.iterdir()), [])
        self.on.since = self.on.serves = None
        self.on.page = False
        self.on.services(copy=[])
        self.assertEqual((self.on.file["maintenance"], self.on.on_page(), self.on.page), ([], set(), False))

    def test_a_page_that_is_down_stops_only_what_newly_goes_to_it(self):
        self.on.breaks_page()
        self.on.services([{**APP, "port": 8443}, WWW, SHOP, route("db.example.net", "db-1")])  # everything else goes on
        self.assertEqual((self.on.on_page(), len(self.on.file["routes"])), (HOSTS, 4))
        written = self.on.file
        for routes in ([*ROUTES, route("new.example.net", "web-1")], [APP, WWW, {**SHOP, "vm": "web-1"}]):
            with self.assertRaises(self.on.state.Stop):
                self.on.services(routes)
            self.assertEqual((self.on.file, self.on.on_page()), (written, HOSTS))

    def test_a_first_route_is_not_written_while_the_page_doesnt_answer(self):
        fresh = Instance(self)
        fresh.services()
        config = fresh.config
        fresh.fetch = lambda url, hostname=None: (200, b"", None) if url == fresh.state.READY_URL else None
        fresh.state.fetch = fresh.fetch
        with self.assertRaises(fresh.state.Stop):
            fresh.state.apply({"tunnel": TUNNEL, "routes": [*ROUTES, route("api.example.net", "web-3")], "copy": ["web-3"], "renamed": []})
        self.assertEqual((fresh.config, fresh.file["routes"]), (config, ROUTES))

    def test_a_route_edited_to_another_instance_follows_it(self):
        self.on.services([{**APP, "vm": "web-2"}, WWW, SHOP])
        self.assertEqual(self.on.on_page(), {"www.example.net"})

    def test_the_last_route_gone_leaves_it_on_and_a_later_one_shows_the_page(self):
        self.on.services([SHOP])
        self.assertEqual((self.on.file["maintenance"], self.on.on_page(), self.on.page), (["web-1"], set(), True))
        self.on.services([SHOP, APP], copy=[])
        self.assertEqual(self.on.on_page(), {"app.example.net"})
        self.on.services([SHOP])
        self.assertEqual(self.on.turn("web-1", "off"), "switched")
        self.assertEqual((self.on.file["maintenance"], self.on.page), ([], False))

    def test_a_rebuilt_instance_has_no_file_and_takes_the_consoles_copy(self):
        rebuilt = Instance(self)
        rebuilt.services(copy=["web-1", "db-1"])
        self.assertEqual((rebuilt.file["maintenance"], rebuilt.on_page()), (["web-1"], HOSTS))

    def test_a_file_someone_removed_leaves_the_page_where_the_configuration_has_it(self):
        (self.on.folder / "op-works.json").unlink()
        self.assertEqual(self.on.state.read()["matches"], False)
        self.assertEqual(self.on.turn("web-1", "off"), "no_route")
        for copy in (None, []):
            self.on.services(copy=copy)
            self.assertEqual((self.on.file["maintenance"], self.on.on_page()), (["web-1"], HOSTS))

    def test_a_file_that_cant_be_read_stops_every_run_and_changes_nothing(self):
        config = self.on.config
        for text in ("{", "[]", "{}", '{"version": 2}', json.dumps({**self.on.file, "maintenance": [1]}), json.dumps({**self.on.file, "routes": [{}]})):
            (self.on.folder / "op-works.json").write_text(text)
            with self.assertRaises(self.on.state.Stop):
                self.on.services(copy=[])
            self.assertEqual(self.on.turn("web-1", "off"), "unreadable")
            self.assertEqual(self.on.config, config)
            self.assertEqual(self.on.state.read()["file"], "unreadable")

    def test_a_configuration_edited_by_hand_is_written_again_from_the_file(self):
        edited = before(ROUTES)  # the app, back on by hand
        self.on.real_replace(str(self.on.folder / "config.yml"), edited, 0o640)
        self.assertIsNone(self.on.claims("web-1"))
        self.assertTrue(self.on.check())
        self.on.services()
        self.assertEqual(self.on.on_page(), HOSTS)
        self.on.real_replace(str(self.on.folder / "config.yml"), edited, 0o640)
        self.assertEqual(self.on.turn("web-2", "on"), "switched")
        self.assertEqual(self.on.on_page(), HOSTS | {"shop.example.net"})


def renamed(routes, old, new, dns=True):
    """main's routes after a rename. dns: whether its DNS name changed too."""
    return [{**r, "vm": new, **({"origin": f"{new}-vm.example.net"} if dns else {})} if r["vm"] == old else r for r in routes]


class RenameTest(unittest.TestCase):
    """An instance in maintenance that is renamed: its page stays up through it, and is no other instance's (INSTANCE-RENAME)."""

    def setUp(self):
        self.on = Instance(self)
        self.on.services()
        self.on.turn("web-1", "on")

    def test_the_renames_tunnel_step_keeps_the_page_up_wherever_it_is_killed(self):
        for dns in (True, False):
            for copy in ([], ["shop-1"]):
                for after in range(4):
                    on = Instance(self)
                    on.services()
                    on.turn("web-1", "on")
                    seen, real = [], on.restart
                    on.restart = lambda real=real, seen=seen, on=on: (real(), seen.append(on.on_page()))
                    on.renamed = renames(("web-1", "shop-1"))
                    main, on.steps, on.kill_after = renamed(ROUTES, "web-1", "shop-1", dns), [], after
                    try:
                        on.services(main, copy=copy)
                    except Killed:
                        on.restart()  # for whatever reason, before anyone tries again
                    on.kill_after = None
                    on.services(main, copy=copy)
                    self.assertTrue(all(hosts == HOSTS for hosts in [*seen, on.on_page()]))
                    self.assertEqual((on.file["maintenance"], on.claims("shop-1"), on.claims("web-1")), (["shop-1"], "on", "off"))
                    self.assertFalse(on.check(main, copy=copy))
                    self.assertEqual((on.turn("shop-1", "off"), on.on_page()), ("switched", set()))

    def test_turning_off_by_the_new_name_takes_the_page_down_before_the_tunnel_step_too(self):
        self.on.renamed = renames(("web-1", "shop-1"))
        self.assertEqual((self.on.turn("shop-1", "off"), self.on.on_page(), self.on.file["maintenance"], self.on.page), ("switched", set(), [], False))
        self.assertEqual((self.on.turn("shop-1", "on"), self.on.on_page(), self.on.claims("shop-1")), ("switched", HOSTS, "on"))

    def test_a_switch_put_back_leaves_the_record_as_it_was(self):
        old, self.on.renamed = self.on.file, renames(("web-1", "shop-1"))
        self.on.connects = lambda text: "20250" in text
        self.assertEqual((self.on.turn("shop-1", "off"), self.on.file, self.on.on_page()), ("put_back", old, HOSTS))
        self.on.connects = lambda text: True
        self.assertEqual(self.on.turn("shop-1", "off"), "switched")

    def test_a_chain_and_a_name_taken_back(self):
        for pairs, name in (((("web-1", "shop-1"), ("shop-1", "store-1")), "store-1"), ((("web-1", "shop-1"), ("shop-1", "web-1")), "web-1"),
                            ((("web-1", "old-1"), ("web-2", "web-1"), ("old-1", "web-2")), "web-2")):  # the last: two that swapped
            with self.subTest(pairs=pairs):
                on = Instance(self)
                on.services()
                on.turn("web-1", "on")
                on.renamed = renames(*pairs)
                self.assertEqual((on.turn(name, "on"), on.file["maintenance"], on.on_page()), ("switched", [name], HOSTS))

    def test_a_reused_name_is_another_instance(self):
        self.on.renamed = renames(("web-1", "shop-1"))
        new = route("new.example.net", "web-1")
        main = [*renamed(ROUTES, "web-1", "shop-1"), new]
        # Whether or not the record had the new name before the new instance came, as after a rename that kept its DNS name.
        for first in (True, False):
            with self.subTest(first=first):
                on = Instance(self)
                on.services()
                on.turn("web-1", "on")
                on.renamed = self.on.renamed
                if first:
                    on.services(main[:-1])
                on.services(main, copy=["shop-1"])
                self.assertEqual((on.file["maintenance"], on.on_page()), (["shop-1"], HOSTS))
                # And once each has its own, the old rename is never taken in again.
                self.assertEqual(on.file["renamed"], self.on.renamed[-1]["at"])
                self.assertEqual((on.turn("web-1", "on"), on.turn("shop-1", "off")), ("switched", "switched"))
                on.services(main, copy=["web-1"])
                self.assertEqual((on.file["maintenance"], on.on_page()), (["web-1"], {"new.example.net"}))

    def test_a_first_route_isnt_one_for_a_renamed_instance(self):
        self.on.renamed = renames(("web-2", "shop-2"))
        self.on.services(renamed(ROUTES, "web-2", "shop-2"), copy=["shop-2"])
        self.assertEqual((self.on.file["maintenance"], self.on.on_page()), (["web-1"], HOSTS))

    def test_a_laptop_that_cant_tell_a_rename_stops_and_leaves_the_page(self):
        config, file = self.on.config, self.on.file
        with self.assertRaises(self.on.state.Stop) as stopped:
            self.on.services(renamed(ROUTES, "web-1", "shop-1"), laptop=True)
        self.assertEqual((stopped.exception.outcome, self.on.config, self.on.file, self.on.on_page()), ("renamed", config, file, HOSTS))
        self.assertIn("app.example.net, www.example.net shows", str(stopped.exception))
        # Once the console has applied it, a laptop's run goes on, and any other change of one does too.
        self.on.renamed = renames(("web-1", "shop-1"))
        self.on.services(renamed(ROUTES, "web-1", "shop-1"))
        more = [*renamed(ROUTES, "web-1", "shop-1"), route("db.example.net", "db-1")]
        self.on.services(more, laptop=True)
        self.assertEqual((self.on.on_page(), len(self.on.file["routes"])), (HOSTS, 4))

    def test_a_rename_that_keeps_its_dns_name_is_no_drift_but_a_real_change_is(self):
        for turn in ("on", "off"):
            on = Instance(self)
            on.services()
            on.turn("web-1", turn)
            on.renamed = renames(("web-1", "shop-1"))
            kept = renamed(ROUTES, "web-1", "shop-1", dns=False)
            with self.subTest(turn=turn):
                self.assertFalse(on.check(kept))
                self.assertTrue(on.check(renamed(ROUTES, "web-1", "shop-1")))  # its DNS name changed too
                self.assertTrue(on.check(kept[:-1]))
                self.assertTrue(on.check([*kept[:-1], {**kept[-1], "vm": "web-3"}]))  # the same origin, another instance
                on.services(kept)
                self.assertEqual([r["vm"] for r in on.file["routes"]], [r["vm"] for r in kept])  # an apply still takes it in
                self.assertFalse(on.check(kept))

    def test_a_rename_of_another_instance_is_no_change_here(self):
        self.on.renamed = renames(("cache-1", "cache-2"))
        self.on.steps = []
        self.assertFalse(self.on.check())
        self.on.services()
        self.on.turn("web-1", "on")
        self.assertEqual((self.on.steps, self.on.file["renamed"]), ([], ""))

    def test_a_record_made_anew_takes_in_no_rename_from_before(self):
        rebuilt = Instance(self)
        rebuilt.renamed = renames(("web-1", "shop-1"))
        rebuilt.services([route("new.example.net", "web-1")], copy=["web-1"])  # another web-1
        rebuilt.services([route("new.example.net", "web-1")])
        self.assertEqual((rebuilt.file["maintenance"], rebuilt.on_page()), (["web-1"], {"new.example.net"}))


class MaintenanceRunTest(unittest.TestCase):
    def setUp(self):
        self.on = Instance(self)
        self.on.services()

    def test_on_and_off(self):
        self.assertEqual((self.on.turn("web-1", "on"), self.on.claims("web-1"), self.on.on_page()), ("switched", "on", HOSTS))
        self.assertEqual((self.on.turn("web-1", "off"), self.on.claims("web-1"), self.on.on_page(), self.on.page), ("switched", "off", set(), False))
        self.assertEqual(self.on.config, before(ROUTES))

    def test_what_is_so_already_restarts_nothing(self):
        self.on.turn("web-1", "on")
        since, self.on.steps = self.on.since, []
        self.assertEqual(self.on.turn("web-1", "on"), "switched")
        self.assertEqual((self.on.steps, self.on.since), ([], since))

    def test_two_apps_on_one_tunnel_both_end_up_as_asked(self):
        for first, second in itertools.product([("web-1", "on"), ("web-1", "off")], [("web-2", "on"), ("web-2", "off")]):
            with self.subTest(first=first, second=second):
                for app in ("web-1", "web-2"):  # each from the other side
                    self.on.turn(app, "off" if dict([first, second])[app] == "on" else "on")
                self.on.turn(*first)
                self.on.turn(*second)
                self.assertEqual(self.on.file["maintenance"], sorted(app for app, turn in (first, second) if turn == "on"))
                self.assertEqual({self.on.claims(app) for app, turn in (first, second) if turn == "on"} - {"on"}, set())
                self.assertEqual(self.on.page, bool(self.on.file["maintenance"]))

    def test_it_changes_one_name_and_nothing_of_main(self):
        old = self.on.file
        self.on.turn("web-1", "on")
        self.assertEqual({**self.on.file, "maintenance": []}, old)

    def test_turning_on_needs_a_route_here(self):
        self.on.steps = []
        self.assertEqual((self.on.turn("db-1", "on"), self.on.steps, self.on.page), ("no_route", [], False))
        self.assertEqual(self.on.turn("db-1", "off"), "switched")  # it is off
        fresh = Instance(self)  # a tunnel from before there was maintenance
        self.assertEqual((fresh.turn("web-1", "on"), fresh.turn("web-1", "off")), ("no_route", "switched"))

    def test_nothing_is_written_when_the_page_or_the_configuration_isnt_right(self):
        self.on.steps = []
        self.on.valid = lambda text: "20250" not in text
        self.assertEqual((self.on.turn("web-1", "on"), self.on.on_page(), self.on.claims("web-1")), ("put_back", set(), "off"))
        self.assertEqual(self.on.steps, ["config.yml.check"])
        self.on.valid = lambda text: True
        for answer in (None, (200, b"", PAGE_TYPE), (503, b"something else", PAGE_TYPE), (200, (ROLE / "files/maintenance.html").read_bytes(), PAGE_TYPE)):
            with self.subTest(answer=answer):
                self.on.state.fetch = lambda url, hostname=None, answer=answer: self.on.fetch(url) if url == self.on.state.READY_URL else answer
                self.assertEqual((self.on.turn("web-1", "on"), self.on.on_page()), ("put_back", set()))
                self.assertEqual(set(self.on.steps), {"config.yml.check"})

    def test_with_the_page_down_each_of_two_apps_can_be_turned_off(self):
        self.on.turn("web-1", "on")
        self.on.turn("web-2", "on")
        self.on.breaks_page()
        self.assertEqual((self.on.turn("web-1", "off"), self.on.claims("web-1"), self.on.on_page()), ("switched", "off", {"shop.example.net"}))
        self.assertIsNone(self.on.claims("web-2"))
        # And not on again, nor another: what is there stays as it is. The script itself refuses, whatever the play did.
        with self.assertRaises(self.on.state.Stop):
            self.on.state.turn({"app": "web-1", "turn": "on", "renamed": []})
        with self.assertRaises(self.on.state.Stop):
            self.on.state.turn({"app": "web-2", "turn": "on", "renamed": []})  # on already, and its page is what isn't right
        self.assertEqual(self.on.on_page(), {"shop.example.net"})
        self.assertEqual((self.on.turn("web-2", "off"), self.on.on_page()), ("switched", set()))

    def test_a_tunnel_that_doesnt_connect_gets_its_old_configuration_back(self):
        self.on.connects = lambda text: "20250" not in text
        self.assertEqual((self.on.turn("web-1", "on"), self.on.claims("web-1"), self.on.on_page(), self.on.page), ("put_back", "off", set(), False))
        self.on.connects = lambda text: True
        self.on.turn("web-1", "on")
        self.on.connects = lambda text: "20250" in text
        self.assertEqual((self.on.turn("web-1", "off"), self.on.claims("web-1"), self.on.on_page()), ("put_back", "on", HOSTS))
        self.on.connects = lambda text: False
        self.assertEqual((self.on.turn("web-1", "off"), self.on.claims("web-1")), ("tunnel_down", None))

    def test_killed_after_each_step_it_is_never_said_to_be_what_it_isnt(self):
        for turn in ("on", "off"):
            for after in itertools.count():
                on = Instance(self)
                on.services()
                if turn == "off":
                    on.turn("web-1", "on")
                on.turn("web-2", "on")  # beside it, which must stay as it is
                if not on.killed(after, "web-1", turn):
                    self.assertGreaterEqual(after, 4)  # validated, file, configuration, restart
                    break
                with self.subTest(turn=turn, after=on.steps[-1]):
                    truth = lambda: "on" if HOSTS <= on.on_page() else "off"
                    self.assertIn(on.claims("web-1"), (None, truth()))
                    self.assertIn("shop.example.net", on.on_page())
                    written = "web-1" in on.file["maintenance"]
                    # A restart for any reason, then: what it loads is told apart too.
                    on.pass_time(5)
                    on.restart()
                    self.assertIn(on.claims("web-1"), (None, truth()))
                    # The next services run finishes what is in the file, and nothing else.
                    on.services(copy=[])
                    self.assertEqual(("web-1" in on.file["maintenance"], on.claims("web-1")), (written, "on" if written else "off"))
                    self.assertEqual(truth(), on.claims("web-1"))
            # And pressing either way settles it, from wherever it was left.
            for after, settle in itertools.product(range(4), ("on", "off")):
                on = Instance(self)
                on.services()
                if turn == "off":
                    on.turn("web-1", "on")
                on.killed(after, "web-1", turn)
                self.assertEqual((on.turn("web-1", settle), on.claims("web-1")), ("switched", settle))

    def test_killed_while_it_puts_the_old_one_back(self):
        for after in range(4, 7):
            on = Instance(self)
            on.services()
            on.connects = lambda text: "20250" not in text
            self.assertTrue(on.killed(after, "web-1", "on"))
            self.assertIn(on.claims("web-1"), (None, "off" if not on.on_page() else "on"))

    def test_the_same_second_doesnt_count_as_after(self):
        self.on.real_replace(str(self.on.folder / "config.yml"), self.on.config, 0o640)
        os.utime(self.on.folder / "config.yml", (int(self.on.since) + 0.9, int(self.on.since) + 0.9))
        self.assertFalse(self.on.state.loaded())
        self.on.pass_time(1)
        self.on.restart()
        self.assertTrue(self.on.state.loaded())
        self.on.since = None
        self.assertFalse(self.on.state.loaded())

    def test_a_page_that_stopped_isnt_on(self):
        self.on.turn("web-1", "on")
        self.on.page = False
        self.assertIsNone(self.on.claims("web-1"))
        self.assertEqual(self.on.state.read()["page"], False)

    def test_a_read_names_no_route(self):
        self.on.turn("web-1", "on")
        self.assertEqual(self.on.state.read(), {"file": "there", "names": ["web-1"], "renamed": "", "matches": True, "loaded": True, "ready": True, "page": True, "answers": {}, "wrong": []})


BUSY = (503, '{\n  "error": "maintenance",\n  "message": "Zurück {{ soon }} $(id) \\"</script>"\n}')
GONE_ON = (429, "[]")


class AnswerTest(unittest.TestCase):
    """JSON in the page's place (MAINTENANCE-JSON): each hostname gets its own instance's, and nothing but a maintenance run changes it."""

    def setUp(self):
        self.on = Instance(self)
        self.on.services()

    def gets(self, on=None):
        """What app's and www's visitors get, both web-1's, and shop's."""
        found = (on or self.on).visitors()
        self.assertEqual(found["app.example.net"], found["www.example.net"])
        return found["app.example.net"], found["shop.example.net"]

    def test_each_instance_has_its_own_and_the_configuration_none_of_it(self):
        self.assertEqual((self.on.turn("web-1", "on", BUSY), self.gets()), ("switched", (BUSY, "app")))
        self.assertEqual((self.on.turn("web-2", "on"), self.gets()), ("switched", (BUSY, "page")))
        self.assertEqual((self.on.turn("web-2", "on", GONE_ON), self.gets()), ("switched", (BUSY, GONE_ON)))
        self.assertNotIn("soon", self.on.config)
        self.assertEqual((self.on.answers.stat().st_mode & 0o777, self.on.answers.parent.stat().st_mode & 0o777), (0o644, 0o755))
        self.assertEqual((self.on.folder / "op-works.json").stat().st_mode & 0o777, 0o600)
        now = self.on.state.read()
        self.assertEqual((now["wrong"], set(now["answers"]), now["page"]), ([], {"web-1", "web-2"}, True))
        self.assertNotIn("soon", json.dumps(now))
        self.assertEqual((self.on.turn("web-1", "off"), self.gets()), ("switched", ("app", GONE_ON)))
        self.assertEqual((self.on.turn("web-2", "off"), self.gets(), self.on.answers.exists()), ("switched", ("app", "app"), False))

    def test_the_digest_is_the_consoles(self):
        self.on.turn("web-1", "on", (503, '{"a": "ü"}'))
        # MaintenanceAnswer#digest's spec has the same one.
        self.assertEqual(self.on.state.read()["answers"], {"web-1": "ddfd8e8e5b6022398648fccaf0c96ab658689cb3a4eedf2e66d05ee547e76d2b"})

    def test_changing_it_restarts_nothing(self):
        self.on.turn("web-1", "on")
        since = self.on.since
        for answer in (BUSY, GONE_ON, None, BUSY):
            self.on.steps = []
            self.assertEqual((self.on.turn("web-1", "on", answer), self.gets(), self.on.since), ("switched", (answer or "page", "app"), since))
            self.assertNotIn("configuration", self.on.steps)

    def test_an_older_role_stops_at_a_file_with_one_and_reads_one_without(self):
        path = self.on.folder / "op-works.json"
        self.assertEqual((json.loads(path.read_text())["version"], "answers" in json.loads(path.read_text())), (1, False))
        self.on.turn("web-1", "on", BUSY)
        self.assertEqual(json.loads(path.read_text())["version"], 2)
        self.on.turn("web-1", "on")
        self.assertEqual((json.loads(path.read_text())["version"], "answers" in json.loads(path.read_text())), (1, False))

    def test_a_services_run_keeps_it_whatever_the_console_says(self):
        self.on.turn("web-1", "on", BUSY)
        more = [*ROUTES, route("new.example.net", "web-1")]
        for copy, answers in ((None, None), ([], None), (["web-1"], {"web-1": GONE_ON}), (["web-1", "web-2"], {"web-2": GONE_ON})):
            for routes in (ROUTES, more):
                self.on.services(routes, copy=copy, answers=answers)
                self.assertEqual(self.on.visitors(), {r["hostname"]: BUSY if r["vm"] == "web-1" else "app" for r in routes})
                self.assertFalse(self.on.check(routes, copy=copy))
        self.on.services(laptop=True)
        self.assertEqual(self.gets(), (BUSY, "app"))

    def test_a_first_route_and_a_rebuilt_tunnel_take_the_consoles(self):
        self.on.turn("web-1", "on")
        self.on.services([*ROUTES, route("api.example.net", "web-3")], copy=["web-1", "web-3"], answers={"web-1": BUSY, "web-3": GONE_ON, "web-9": BUSY})
        self.assertEqual(self.on.visitors(), {"app.example.net": "page", "www.example.net": "page", "shop.example.net": "app", "api.example.net": GONE_ON})
        rebuilt = Instance(self)
        rebuilt.services(copy=["web-1", "web-2"], answers={"web-1": BUSY})
        self.assertEqual(self.gets(rebuilt), (BUSY, "page"))

    def test_a_route_that_goes_to_another_instance_gets_that_ones(self):
        self.on.turn("web-1", "on", BUSY)
        self.on.turn("web-2", "on", GONE_ON)
        self.on.services([{**APP, "vm": "web-2"}, WWW, SHOP])
        self.assertEqual(self.on.visitors(), {"app.example.net": GONE_ON, "www.example.net": BUSY, "shop.example.net": GONE_ON})

    def test_an_answer_stays_until_cloudflared_lets_go_of_its_hostname(self):
        self.on.turn("web-1", "on", BUSY)
        self.on.state.apply({"tunnel": TUNNEL, "routes": [SHOP], "copy": None, "renamed": []})  # written, not restarted yet
        self.assertEqual(self.on.fetch(self.on.state.PAGE_URL + "/", "app.example.net")[0], 503)
        self.assertIn("application/json", self.on.fetch(self.on.state.PAGE_URL + "/", "app.example.net"))
        self.on.restart()
        self.on.services([SHOP])
        self.assertFalse(self.on.answers.exists())

    def test_a_rename_takes_it_along(self):
        for turned in (False, True):
            on = Instance(self)
            on.services()
            on.turn("web-1", "on", BUSY)
            on.renamed = renames(("web-1", "store-1"), ("web-2", "web-1"))
            if turned:
                self.assertEqual(on.turn("web-1", "on"), "switched")  # another web-1
            on.services(renamed(renamed(ROUTES, "web-1", "store-1"), "web-2", "web-1"))
            self.assertEqual((self.gets(on), set(on.state.read()["answers"])), ((BUSY, "page" if turned else "app"), {"store-1"}))

    def test_a_switch_put_back_puts_it_back(self):
        self.on.turn("web-1", "on", BUSY)
        self.on.connects = lambda text: "20250" in text
        self.assertEqual((self.on.turn("web-1", "off"), self.gets()), ("put_back", (BUSY, "app")))
        self.on.connects = lambda text: "shop" in text and text.count("20250") == 2
        self.assertEqual((self.on.turn("web-2", "on", GONE_ON), self.gets(), self.on.state.read()["wrong"]), ("put_back", (BUSY, "app"), []))
        self.assertEqual(set(json.loads(self.on.answers.read_text())), HOSTS)
        self.on.connects = lambda text: True
        self.on.breaks_page()
        file, config = self.on.file, self.on.config
        self.assertEqual(self.on.turn("web-1", "on", GONE_ON), "put_back")
        self.assertEqual((self.on.file, self.on.config), (file, config))
        self.on.page = True
        self.assertEqual(self.gets(), (BUSY, "app"))

    def test_nothing_is_switched_when_the_server_sends_something_else(self):
        self.on.server.own_answer = lambda path, headers: None  # as one from before there were answers does
        self.assertEqual((self.on.turn("web-1", "on", BUSY), self.on.on_page(), self.on.file["maintenance"]), ("put_back", set(), []))
        self.on.server.own_answer = lambda path, headers: (503, b"{}")
        self.assertEqual((self.on.turn("web-1", "on", BUSY), self.on.on_page()), ("put_back", set()))

    def test_an_edited_answers_file_is_said_and_put_right(self):
        self.on.turn("web-1", "on", BUSY)
        self.on.turn("web-2", "on")
        for text in ("{", json.dumps({"app.example.net": {"code": 200, "body": "1"}, "shop.example.net": {"code": 200, "body": "1"}})):
            self.on.answers.write_text(text)
            self.assertIn("web-1", self.on.state.read()["wrong"])
            self.assertTrue(self.on.check())
            self.on.services()
            self.assertEqual((self.gets(), self.on.state.read()["wrong"], self.on.check()), ((BUSY, "page"), [], False))

    def test_what_cant_be_sent_is_refused_and_changes_nothing(self):
        deep, long = "[" * 3000 + "]" * 3000, json.dumps("x" * 4095)
        given = [{"code": code, "body": "W10="} for code in (199, 201, 204, 302, 399, 502, 504, 520, 530, 600, "503", True, None)]
        given += [sent((503, body)) for body in ("", "{", "NaN", "[Infinity]", '{"a": 1,}', deep, long)] + [{"code": 503, "body": "%"}, {"code": 503, "body": base64.b64encode(b'"\xff"').decode()}, {"code": 503}, []]
        self.on.steps = []
        for answer in given:
            for command in (self.on.state.look, self.on.state.turn):
                with self.assertRaises(self.on.state.Stop, msg=str(answer)[:60]) as stopped:
                    command({"app": "web-1", "turn": "on", "renamed": [], "answer": answer})
                self.assertEqual(stopped.exception.outcome, "put_back")
        self.assertEqual((self.on.steps, self.on.answers.exists()), ([], False))
        for code in (200, 400, 501, 503, 505, 519, 531, 599):
            self.assertEqual(self.on.turn("web-1", "on", (code, json.dumps("x" * 4094))), "switched")

    def test_a_record_with_one_that_cant_be_sent_isnt_read(self):
        self.on.turn("web-1", "on", BUSY)
        path = self.on.folder / "op-works.json"
        good = json.loads(path.read_text())
        for wrong in ({"version": 1}, {"answers": {}}, {"answers": []}, {"answers": {"web-2": good["answers"]["web-1"]}}, {"answers": {"web-1": {"code": 302, "body": "1"}}}, {"answers": {"web-1": {"code": 503, "body": "{"}}}):
            path.write_text(json.dumps({**good, **wrong}))
            self.assertEqual((self.on.state.read()["file"], self.on.turn("web-1", "off"), self.gets_as_loaded()), ("unreadable", "unreadable", BUSY))

    def gets_as_loaded(self):
        code, body, _ = self.on.fetch(self.on.state.PAGE_URL + "/", "app.example.net")
        return code, body.decode()

    def test_killed_after_each_step_nothing_else_than_the_old_or_the_new_is_sent_and_a_press_settles_it(self):
        for start, answer in ((None, BUSY), (GONE_ON, BUSY), (GONE_ON, None)):  # from the app, from another, to the page
            for after in itertools.count():
                on = Instance(self)
                on.services()
                if start:
                    on.turn("web-1", "on", start)
                on.turn("web-2", "on")
                killed = on.killed(after, "web-1", "on", answer)
                self.assertIn(self.gets(on)[0], (start or "app", answer or "page"))
                self.assertEqual(self.gets(on)[1], "page")
                on.pass_time(5)
                on.restart()
                self.assertIn(self.gets(on)[0], (start or "app", answer or "page"))
                now = on.state.read()
                if self.gets(on)[0] != "app" and not now["wrong"]:  # what the record says is what is sent
                    self.assertEqual("web-1" in now["answers"], self.gets(on)[0] != "page")
                on.services()
                self.assertEqual((on.state.read()["wrong"], on.check()), ([], False))
                self.assertEqual((on.turn("web-1", "on", answer), self.gets(on)), ("switched", (answer or "page", "page")))
                if not killed:
                    break
            self.assertGreaterEqual(after, 1)


class ServesTest(unittest.TestCase):
    """Before a hostname's DNS record moves to this tunnel (TUNNEL-ROUTE-TAKEOVER)."""

    def setUp(self):
        self.instance = Instance(self)

    def refused(self, *hostnames):
        with self.assertRaises(self.instance.state.Stop) as stop:
            self.instance.state.serves({"hostnames": list(hostnames)})
        return stop.exception.outcome

    def test_only_what_cloudflared_has_loaded_and_is_connected_with(self):
        self.assertEqual(self.refused("app.example.net"), "no_route")  # nothing applied yet
        self.instance.services([SHOP])
        self.assertEqual(self.refused("shop.example.net", "app.example.net"), "no_route")
        self.instance.services([SHOP, APP])
        steps = list(self.instance.steps)
        self.assertEqual(self.instance.state.serves({"hostnames": ["shop.example.net", "app.example.net"]}), {"serves": True})
        self.assertEqual(self.instance.steps, steps)

    def test_not_before_its_restart_nor_while_it_isnt_connected(self):
        self.instance.services([SHOP])
        self.instance.state.apply({"tunnel": TUNNEL, "routes": [SHOP, APP], "copy": None, "renamed": []})
        self.assertEqual(self.refused("app.example.net"), "not_connected")
        self.instance.restart()
        self.instance.connects = lambda text: False
        self.assertEqual(self.refused("app.example.net"), "not_connected")
        self.instance.connects = lambda text: True
        self.instance.state.write_config(self.instance.config.replace("app.example.net", "old.example.net"))
        self.assertEqual(self.refused("app.example.net"), "not_loaded")

    def test_the_play_fails_unless_it_says_so(self):
        play = yaml.safe_load((ROOT / "tunnel_ready.yml").read_text())[0]
        task = play["tasks"][-1]
        self.assertIn("tunnel_state.py serves", task["ansible.builtin.script"]["cmd"])
        for stdout, fails in {'{"serves": true}': False, '{"outcome": "not_connected", "why": "x"}': True, "": True}.items():
            found = Templar(loader=DataLoader(), variables={"tunnel_ready_found": {"stdout": stdout}}).template(trust_as_template("{{ " + task["failed_when"] + " }}"))
            self.assertIs(found, fails, stdout)


class CommandTest(unittest.TestCase):
    def test_prints_one_object_and_fails_only_a_services_run(self):
        on = Instance(self)
        given = json.dumps({"tunnel": TUNNEL, "routes": ROUTES, "copy": None, "renamed": []})

        def main(*argv):
            with mock.patch("builtins.print") as printed:
                code = on.state.main(["tunnel_state.py", *argv])
            return code, json.loads(printed.call_args.args[0])

        self.assertEqual(main("plan", given), (0, {"check": [], "changed": True, "page": False, "maintenance": []}))
        self.assertIsNone(on.config)
        self.assertEqual(main("apply", given)[0], 0)
        self.assertEqual(main("stale"), (0, {"stale": True}))
        self.assertEqual(main("look", '{"app": "db-1", "turn": "on", "renamed": []}')[1]["outcome"], "no_route")
        (on.folder / "op-works.json").write_text("{")
        self.assertEqual([main("plan", given)[0], main("apply", given)[0], main("turn", '{"app": "web-1", "turn": "off", "renamed": []}')[0]], [1, 1, 0])
        self.assertEqual(main("read")[1]["file"], "unreadable")


class PageTest(unittest.TestCase):
    def setUp(self):
        self.page = script("maintenance_page")
        self.html = (ROLE / "files/maintenance.html").read_bytes()
        self.answer = self.page.answer(self.html)
        self.answers = Path(tempfile.mkdtemp()) / "answers.json"
        self.addCleanup(shutil.rmtree, self.answers.parent)
        self.page.SECONDS = 1
        self.listener = socket.create_server(("127.0.0.1", 0))
        self.addCleanup(self.listener.close)
        self.addCleanup(self.listener.shutdown, socket.SHUT_RDWR)  # before it: closing alone leaves accept() waiting on its number, which another test's file may get
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        while True:
            try:
                client, _ = self.listener.accept()
            except OSError:
                return
            threading.Thread(target=self.page.serve, args=(client, self.answer, str(self.answers)), daemon=True).start()

    def ask(self, method, path="/", body=None, headers=None):
        connection = http.client.HTTPConnection(*self.listener.getsockname(), timeout=5)
        self.addCleanup(connection.close)
        connection.request(method, path, body=body, headers=headers or {})
        answer = connection.getresponse()
        return answer, answer.read()

    def test_every_request_gets_the_page_with_503(self):
        for method, path in (("GET", "/"), ("GET", "/any/path?x=1"), ("POST", "/hooks"), ("PUT", "/"), ("DELETE", "/a"), ("OPTIONS", "*"), ("BREW", "/")):
            answer, body = self.ask(method, path, headers={"Host": "app.example.net"})
            self.assertEqual((answer.status, body), (503, self.html), method)
        self.assertEqual(answer.getheader("Content-Type"), "text/html; charset=utf-8")
        self.assertEqual((answer.getheader("Cache-Control"), answer.getheader("Retry-After")), ("no-store", "300"))
        self.assertIn("default-src 'none'", answer.getheader("Content-Security-Policy"))
        self.assertIsNone(answer.getheader("Server"))

    def test_a_head_gets_no_body(self):
        answer, body = self.ask("HEAD")
        self.assertEqual((answer.status, body, answer.getheader("Content-Length")), (503, b"", str(len(self.html))))

    def test_a_large_body_is_dropped_and_still_answered(self):
        answer, body = self.ask("POST", "/upload", body=b"x" * (4 * 1024 * 1024))
        self.assertEqual((answer.status, body), (503, self.html))

    def test_a_client_that_asks_for_nothing_is_let_go(self):
        with socket.create_connection(self.listener.getsockname(), timeout=5) as client:
            client.sendall(b"GET / HTTP/1.1\r\n")
            self.assertEqual(client.recv(10), b"")

    def test_each_hostname_gets_its_own_json_as_typed(self):
        typed = '{\n  "error": "maintenance",\n  "message": "Zurück — {{ soon }} $(id) \\"</script>"\n}'
        self.answers.write_text(json.dumps({"api.example.net": {"code": 503, "body": typed}, "v2.example.net": {"code": 200, "body": "[]"}, "old.example.net": {"code": 599, "body": "null"}}))
        for method, path in (("GET", "/"), ("POST", "/v1/items?x=1"), ("PUT", "/"), ("DELETE", "/a"), ("OPTIONS", "/"), ("BREW", "/")):
            answer, body = self.ask(method, path, headers={"Host": "api.example.net"})
            self.assertEqual((answer.status, body.decode(), answer.getheader("Content-Type"), answer.getheader("Retry-After")), (503, typed, "application/json", "300"), method)
        self.assertEqual((answer.getheader("Cache-Control"), answer.getheader("X-Content-Type-Options"), answer.getheader("Access-Control-Allow-Origin")), ("no-store", "nosniff", "*"))
        for hostname, expected in {"V2.example.NET:443": (200, b"[]", None), "old.example.net": (599, b"null", None)}.items():
            answer, body = self.ask("GET", headers={"Host": hostname})
            self.assertEqual((answer.status, body, answer.getheader("Retry-After")), expected)
        answer, body = self.ask("HEAD", headers={"Host": "api.example.net"})
        self.assertEqual((answer.status, body, answer.getheader("Content-Length")), (503, b"", str(len(typed.encode()))))
        # A new one restarts nothing.
        self.answers.write_text(json.dumps({"api.example.net": {"code": 429, "body": "1"}}))
        answer, body = self.ask("GET", headers={"Host": "api.example.net"})
        self.assertEqual((answer.status, body, answer.getheader("Retry-After")), (429, b"1", "300"))

    def test_whatever_isnt_sure_gets_the_page(self):
        good = json.dumps({"api.example.net": {"code": 200, "body": "[]"}})
        self.answers.write_text(good)
        for head in ("GET / HTTP/1.0\r\n\r\n", "GET / HTTP/1.1\r\nHost: other.example.net\r\n\r\n", "GET / HTTP/1.1\r\nHost: api.example.net\r\nHost: other.example.net\r\n\r\n", "GET / HTTP/1.1\r\nHost:\r\n\r\n"):
            with socket.create_connection(self.listener.getsockname(), timeout=5) as client:
                client.sendall(head.encode())
                self.assertTrue(client.makefile("rb").read().endswith(self.html), head)
        for text in ("", "[]", "{", '{"api.example.net": 1}', '{"api.example.net": {"code": 200}}', "[" * 100000):
            self.answers.write_text(text)
            answer, body = self.ask("GET", headers={"Host": "api.example.net"})
            self.assertEqual((answer.status, body), (503, self.html), text[:40])
            self.assertIsNone(answer.getheader("Access-Control-Allow-Origin"))

    def test_a_browser_may_ask_from_another_site(self):
        self.answers.write_text(json.dumps({"api.example.net": {"code": 503, "body": "[]"}}))
        asks = {"Host": "api.example.net", "Origin": "https://app.example.net", "Access-Control-Request-Method": "PATCH", "Access-Control-Request-Headers": "authorization, content-type"}
        answer, body = self.ask("OPTIONS", "/v1", headers=asks)
        self.assertEqual((answer.status, body, answer.getheader("Access-Control-Allow-Origin")), (204, b"", "*"))
        self.assertEqual((answer.getheader("Access-Control-Allow-Methods"), answer.getheader("Access-Control-Allow-Headers")), ("PATCH", "authorization, content-type"))
        # Not what isn't a name, and never for a hostname that has the page.
        answer, _ = self.ask("OPTIONS", headers={**asks, "Access-Control-Request-Method": "GET; x", "Access-Control-Request-Headers": "a b"})
        self.assertEqual((answer.status, answer.getheader("Access-Control-Allow-Methods"), answer.getheader("Access-Control-Allow-Headers")), (204, None, None))
        self.assertEqual(self.ask("OPTIONS", headers={**asks, "Host": "app.example.net"})[0].status, 503)

    def test_the_check_before_a_switch_asks_this_server_as_a_visitor(self):
        state = script("tunnel_state")
        state.PAGE_URL, state.PAGE = "http://127.0.0.1:%d" % self.listener.getsockname()[1], str(ROLE / "files/maintenance.html")
        ours = {"code": 503, "body": BUSY[1]}
        self.answers.write_text(json.dumps({"api.example.net": ours}))
        self.assertEqual([state.sends("api.example.net", ours), state.sends("app.example.net", None), state.page_answers()], [True] * 3)
        for hostname, answer in (("api.example.net", None), ("app.example.net", ours), ("api.example.net", {**ours, "code": 500}), ("api.example.net", {**ours, "body": ours["body"] + " "})):
            self.assertFalse(state.sends(hostname, answer))

    def test_too_many_open_connections_dont_stop_it(self):
        client = mock.Mock()
        server = mock.MagicMock()
        server.__enter__.return_value = server
        server.accept.side_effect = [OSError(errno.EMFILE, "Too many open files"), OSError(errno.ECONNABORTED, "gone"), (client, None), OSError(errno.EBADF, "closed")]
        with mock.patch.object(self.page.socket, "create_server", return_value=server), mock.patch.object(self.page, "serve") as serve, mock.patch.object(self.page.time, "sleep"):
            with self.assertRaises(OSError) as ended:  # one that won't pass still ends it, and systemd starts it again
                self.page.main(str(ROLE / "files/maintenance.html"), str(self.answers))
        self.assertEqual(ended.exception.errno, errno.EBADF)
        serve.assert_called_once_with(client, self.answer, str(self.answers))
        self.assertIn("Restart=", (ROLE / "templates/op-works-maintenance.service.j2").read_text())

    def test_it_listens_on_loopback_alone(self):
        self.assertEqual(self.page.ADDRESS, ("127.0.0.1", 20250))
        self.assertEqual(script("tunnel_state").PAGE_URL, "http://127.0.0.1:20250")

    def test_the_page_is_the_approved_one_and_asks_for_nothing(self):
        self.assertEqual(self.html, (ROOT.parent / "docs/mockups/console/maintenance-page.html").read_bytes())
        for word in (b"http", b"src=", b"href=", b"<script", b"url(", b"@import", b"op-works", b"Homelab"):
            self.assertNotIn(word, self.html)


def tasks(path):
    found = yaml.safe_load((ROOT / path).read_text())
    return found[0]["tasks"] if "hosts" in found[0] else found


def flat(items):
    for task in items:
        yield task
        yield from flat(task.get("block", []) + task.get("rescue", []) + task.get("always", []))


GONE = "Remove cloudflared's configuration, the maintenance page and its record"
REMOVED = next(t for t in tasks("cloudflare_tunnel_remove.yml") if t["name"] == GONE)["loop"]


def templated(text, **variables):
    return Templar(loader=DataLoader(), variables=variables).template(trust_as_template(text))


class PlaysTest(unittest.TestCase):
    def setUp(self):
        self.role = list(flat(tasks("roles/cloudflare_tunnel/tasks/main.yml")))
        self.names = [t.get("name") for t in self.role]

    def test_the_role_has_the_page_up_before_it_writes_and_down_only_after_a_restart(self):
        order = ["Compare the routes and the configuration with what is on the instance", "Have the maintenance page while an instance is in maintenance",
                 "Write the routes, and cloudflared's configuration from them", "Start cloudflared", "Look whether cloudflared started before its configuration was written",
                 "Restart cloudflared now if it must be", "Stop the maintenance page when no instance is in maintenance"]
        self.assertEqual([n for n in self.names if n in order], order)

    def test_the_role_gives_the_script_mains_routes_and_the_consoles_copy(self):
        compare = next(t for t in self.role if t["name"].startswith("Compare the routes"))
        defaults = yaml.safe_load((ROLE / "defaults/main.yml").read_text())
        for given, expected in (({}, None), ({"cloudflare_tunnel_maintenance": []}, []), ({"cloudflare_tunnel_maintenance": ["web-1"]}, ["web-1"])):
            found = {"cloudflare_tunnel_id": TUNNEL, "cloudflare_tunnel_routes": ROUTES, "cloudflare_tunnel_maintenance": defaults["cloudflare_tunnel_maintenance"],
                     "cloudflare_tunnel_renamed": defaults["cloudflare_tunnel_renamed"], "cloudflare_tunnel_maintenance_answers": defaults["cloudflare_tunnel_maintenance_answers"], "cloudflare_tunnel_new": defaults["cloudflare_tunnel_new"], "cloudflare_tunnel_hold": defaults["cloudflare_tunnel_hold"], "cloudflare_tunnel_before": defaults["cloudflare_tunnel_before"], **given}
            found["cloudflare_tunnel_given"] = {k: trust_as_template(v) for k, v in compare["vars"]["cloudflare_tunnel_given"].items()}
            command = Templar(loader=DataLoader(), variables=found).template(trust_as_template(compare["ansible.builtin.script"]["cmd"]))
            words = shlex.split(command)
            self.assertEqual(words[:2], ["tunnel_state.py", "plan"])
            self.assertEqual(json.loads(words[2]), {"tunnel": TUNNEL, "routes": ROUTES, "copy": expected, "answers": None, "renamed": None, "new": False, "held": [], "instances": {}, "before": None})
        write = next(t for t in self.role if t["name"].startswith("Write the routes"))
        self.assertEqual(write["vars"], compare["vars"])
        self.assertIn("not ansible_check_mode", write["when"])

    def test_apt_reads_its_lists_before_the_repository_is_put_right_only_for_the_missing_library(self):
        names = [t["name"] for t in self.role]
        library = next(t for t in self.role if t["name"] == "Install Python's library for the repository")
        before = self.role[:names.index("Add Cloudflare's apt repository")]
        self.assertEqual([t["name"] for t in before if "ansible.builtin.apt" in t], [library["name"]])
        for there in (True, False):
            self.assertIs(templated("{{ " + library["when"] + " }}", cloudflare_tunnel_deb822={"stat": {"exists": there}}), not there)

    def test_a_run_cut_off_before_its_restart_is_put_right_by_the_next(self):
        stale = next(t for t in self.role if t["name"] == "Look whether cloudflared started before its configuration was written")
        handler, = yaml.safe_load((ROLE / "handlers/main.yml").read_text())
        self.assertEqual(stale["notify"], handler["name"])
        self.assertEqual(handler["ansible.builtin.systemd_service"]["state"], "restarted")
        for answer in (True, False):
            changed = templated("{{ " + stale["changed_when"] + " }}", cloudflare_tunnel_stale={"stdout": json.dumps({"stale": answer})})
            self.assertIs(changed, answer)

    def test_a_page_that_doesnt_start_stops_no_services_run_and_no_turn_off(self):
        have = next(t for t in self.role if t["name"].startswith("Have the maintenance page"))
        self.assertEqual([list(t)[1] for t in have["block"] + have["rescue"]], ["ansible.builtin.include_tasks", "ansible.builtin.debug"])
        have = next(t for t in flat(tasks("maintenance.yml")) if t["name"] == "Have the maintenance page")
        self.assertEqual(have["block"][0]["ansible.builtin.include_role"]["tasks_from"], "page")
        rescue, = have["rescue"]
        self.assertEqual([templated("{{ " + rescue["ansible.builtin.assert"]["that"] + " }}", maintenance_turn=turn) for turn in ("on", "off")], [False, True])

    def test_the_report_is_the_looks_when_the_switch_was_skipped(self):
        report = next(t for t in tasks("maintenance.yml") if t["name"] == "Report it")
        skipped = {"changed": False, "skipped": True, "skip_reason": "Conditional result was False", "false_condition": "maintenance_found.outcome is not defined"}
        no_route = {"outcome": "no_route", "why": "no route on this tunnel goes to web-1 yet"}
        switched, stopped = {"outcome": "switched", "maintenance": ["web-1"]}, {"outcome": "unknown", "why": "it stopped"}
        now = {"file": "there", "names": []}
        for look, given, expected in ((no_route, {"maintenance_switch": skipped}, no_route), ({"outcome": "unreadable", "why": "x"}, {"maintenance_switch": skipped}, {"outcome": "unreadable", "why": "x"}),
                                      ({"page": True}, {"maintenance_switch": {"stdout": json.dumps(switched), "rc": 0}}, switched),
                                      ({"page": True}, {"maintenance_switch": {"stdout": "", "rc": 1}, "maintenance_stopped": stopped}, stopped), ({"page": True}, {"maintenance_stopped": stopped}, stopped)):
            with self.subTest(look=look, given=given):
                found = {"maintenance_look": {"stdout": json.dumps(look)}, "maintenance_now": {"stdout": json.dumps(now)}, **given}
                found["maintenance_result"] = trust_as_template(report["vars"]["maintenance_result"])
                line = templated(report["ansible.builtin.debug"]["msg"], **found)
                self.assertEqual(json.loads(line.removeprefix("OP_WORKS_MAINTENANCE ")), {**expected, "now": now})

    def test_a_maintenance_run_gives_the_script_the_consoles_renames_both_times(self):
        given = renames(("web-1", "shop-1"))
        found = [t["ansible.builtin.script"]["cmd"] for t in flat(tasks("maintenance.yml")) if "maintenance_app" in str(t.get("ansible.builtin.script"))]
        self.assertEqual(len(found), 2)
        refuse = tasks("maintenance.yml")[0]["ansible.builtin.assert"]["that"]
        self.assertIn("maintenance_renamed is sequence", refuse)  # never without them: the page could stay up under an old name
        for cmd, command in zip(found, ("look", "turn")):
            words = shlex.split(templated(cmd, maintenance_app="shop-1", maintenance_turn="off", maintenance_renamed=given))
            self.assertEqual((words[1], json.loads(words[2])), (command, {"app": "shop-1", "turn": "off", "answer": None, "renamed": given}))
            words = shlex.split(templated(cmd, maintenance_app="shop-1", maintenance_turn="on", maintenance_renamed=[], maintenance_answer=sent((503, '{"a": "{{ b }}"}'))))
            self.assertEqual(json.loads(words[2])["answer"], sent((503, '{"a": "{{ b }}"}')))
        for given, right in ((None, True), (sent((503, "[]")), True), ({"code": "503", "body": "W10="}, False), ({"code": 503, "body": "{{ x }}"}, False)):
            self.assertIs(templated("{{ " + next(t for t in refuse if "maintenance_answer" in t) + " }}", maintenance_answer=given), right)

    def test_the_unit_is_shut_in(self):
        unit = (ROLE / "templates/op-works-maintenance.service.j2").read_text()
        for line in ("DynamicUser=yes", "IPAddressDeny=any", "IPAddressAllow=localhost", "TasksMax=32", "MemoryMax=64M", "NoNewPrivileges=yes", "CapabilityBoundingSet=", "ProtectSystem=strict",
                     "Before=cloudflared.service", "WantedBy=multi-user.target", "RestrictAddressFamilies=AF_INET"):
            self.assertIn(line + "\n", unit)
        ours = (ROLE / "templates/cloudflared.service.j2").read_text().split("NoNewPrivileges")[1].split("Restart=")[0].splitlines()
        self.assertEqual([line for line in ours if line.startswith(("Protect", "Private", "Lock", "SystemCall", "RestrictName")) and line not in unit.splitlines()], [])

    def test_nothing_is_installed_for_it(self):
        text = "".join((ROOT / p).read_text() for p in ("roles/cloudflare_tunnel/tasks/page.yml", "roles/cloudflare_tunnel/tasks/page_stop.yml", "maintenance.yml"))
        for module in ("ansible.builtin.apt", "ansible.builtin.package", "ansible.builtin.pip", "get_url"):
            self.assertNotIn(module, text)

    def test_a_maintenance_run_takes_nothing_from_main_but_the_page(self):
        found = list(flat(tasks("maintenance.yml")))
        self.assertEqual([t["ansible.builtin.include_role"] for t in found if "ansible.builtin.include_role" in t],
                         [{"name": "cloudflare_tunnel", "tasks_from": "origins"}, {"name": "cloudflare_tunnel", "tasks_from": "page"}, {"name": "cloudflare_tunnel", "tasks_from": "page_stop"}])
        text = (ROOT / "maintenance.yml").read_text()
        self.assertNotIn("cloudflare_tunnel_routes", text)
        self.assertNotIn("cloudflare_tunnel_maintenance", text)

    def test_the_report_says_unknown_only_once_the_switch_began(self):
        note = next(t for t in flat(tasks("maintenance.yml")) if t["name"] == "Note that it stopped")["ansible.builtin.set_fact"]["maintenance_stopped"]
        for switch, expected in (({}, "put_back"), ({"maintenance_switch": {"rc": 1}}, "unknown")):
            found = Templar(loader=DataLoader(), variables={"ansible_failed_result": {"msg": "no"}, **switch}).template(trust_as_template(note))
            self.assertEqual(found, {"outcome": expected, "why": "no"})

    def test_removing_the_tunnel_leaves_no_page_unit_or_file(self):
        found = tasks("cloudflare_tunnel_remove.yml")
        gone = next(t for t in found if t["name"] == GONE)
        # The configuration before the record, so that a run cut off between them doesn't bring the page back.
        self.assertEqual(gone["loop"], ["/etc/cloudflared/config.yml", "/etc/systemd/system/op-works-maintenance.service", "/usr/local/share/op-works/maintenance.html", "/usr/local/lib/op-works/maintenance_page.py", "/etc/op-works-maintenance", "/etc/cloudflared/op-works.json"])
        defaults = yaml.safe_load((ROLE / "defaults/main.yml").read_text())
        self.assertTrue({defaults["cloudflare_tunnel_page"], defaults["cloudflare_tunnel_page_server"], str(Path(defaults["cloudflare_tunnel_answers"]).parent)} <= set(gone["loop"]))
        self.assertEqual(script("tunnel_state").ANSWERS, defaults["cloudflare_tunnel_answers"])
        self.assertIn("{{ cloudflare_tunnel_page }} {{ cloudflare_tunnel_answers }}\n", (ROLE / "templates/op-works-maintenance.service.j2").read_text())
        names = [t["name"] for t in found]
        self.assertLess(names.index("Stop and disable cloudflared"), names.index("Stop the maintenance page"))
        self.assertLess(names.index("Stop the maintenance page"), names.index(GONE))


if __name__ == "__main__":
    unittest.main()
