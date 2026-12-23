"""docs/runbooks/firewall-cleanup/inventory.py (FIREWALL-CLEANUP-SPIKE): what it lists, what it hides and that it only
reads. OPNsense is a stand-in on this machine with made-up rules, in the shapes of OPNsense 26.7's source."""
import base64
import contextlib
import importlib.util
import io
import json
import os
import ssl
import stat
import subprocess
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[2] / "docs/runbooks/firewall-cleanup/inventory.py"
SPEC = importlib.util.spec_from_file_location("firewall_inventory", SCRIPT)
inventory = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(inventory)

SECRETS = ["alias-password", "alias-user", "url-password", "url-token", "0f9a8b7c6d5e4f3a2b1c", "hash-of-root", "vpn-private-key", "api-secret", "api-key"]


def uuid(n):
    return f"00000000-0000-4000-8000-{n:012d}"


def mvc(n, description, **fields):
    return {"uuid": uuid(n), "enabled": "1", "sequence": str(n), "action": "pass", "%action": "Pass", "quick": "1", "interface": "opt1", "%interface": "Protected",
            "direction": "in", "ipprotocol": "inet", "%ipprotocol": "IPv4", "protocol": "TCP", "source_net": "any", "destination_net": "any", "description": description, **fields}


def answers():
    return {
        "interfaces/assignment/search_item": [
            {"uuid": "opt1", "identifier": "opt1", "descr": "Protected", "if": "vlan01", "enable": "1", "ipaddr": "10.0.1.1/24"},
            {"uuid": "wan", "identifier": "wan", "descr": "", "if": "igb0", "enable": "1", "type4": "dhcp", "%type4": "DHCP"}],
        "interfaces/vlan_settings/search_item": [{"vlanif": "vlan01", "tag": "101"}, {"vlanif": "vlan09", "tag": "109"}],
        "kea/dhcpv4/search_subnet": [{"subnet": "10.0.1.0/24", "pools": "10.0.1.50-10.0.1.99", "description": "protected"}],
        "firewall/alias/search_item": [
            {"uuid": uuid(1), "enabled": "1", "name": "web_hosts", "type": "host", "%type": "Host(s)", "content": "10.0.1.5\n10.0.1.6", "description": "web"},
            {"uuid": uuid(2), "enabled": "1", "name": "inner", "type": "host", "content": "10.0.1.7", "description": ""},
            {"uuid": uuid(3), "enabled": "1", "name": "outer", "type": "networkgroup", "content": "inner", "description": ""},
            {"uuid": uuid(4), "enabled": "1", "name": "feed", "type": "urltable", "username": "alias-user", "password": "alias-password",
             "content": "https://me:url-password@lists.example.com/a/0f9a8b7c6d5e4f3a2b1c/ips.txt?t=url-token", "description": "spike list"},
            {"uuid": uuid(5), "enabled": "1", "name": "old_ports", "type": "port", "content": "8443", "description": ""},
            {"uuid": uuid(6), "enabled": "1", "name": "opw_db_1a2b3c", "type": "host", "content": "10.0.1.8", "description": "opw db host"},
            {"uuid": "bogons", "enabled": "1", "name": "bogons", "type": "external", "content": "", "description": "bogon networks (internal)"}],
        "firewall/filter/search_rule": [
            mvc(1, "web in", destination_net="web_hosts", destination_port="443", log="1"),
            mvc(2, "web in again", destination_net="web_hosts", destination_port="443"),
            mvc(3, "a | b @someone", enabled="0", source_not="1", source_net="10.0.9.0/24", gateway="GW2"),
            mvc(4, "opw db rule r1", destination_net="opw_db_1a2b3c"),
            mvc(5, "spike t_scratch1 dns"),
            {"uuid": "abc123", "legacy": True, "is_automatic": False, "enabled": "1", "interface": "Protected", "action": "pass", "%action": "Pass", "description": "old page rule",
             "source_net": "any", "destination_net": "10.0.1.9", "destination_port": 22},
            {"uuid": "def456", "legacy": True, "is_automatic": True, "enabled": "1", "interface": "", "action": "block", "%action": "Block", "description": "Default deny", "source_net": "bogons"}],
        "firewall/d_nat/search_rule": [
            {"uuid": uuid(7), "sequence": "1", "disabled": "0", "interface": "wan", "%interface": "WAN", "protocol": "tcp", "destination.network": "wanip", "destination.port": "2222",
             "target": "10.0.1.9", "local-port": "22", "descr": "ssh forward", "pass": "pass"}],
        "firewall/source_nat/search_rule": [
            {"uuid": uuid(8), "sequence": "1", "enabled": "1", "interface": "wan", "%interface": "WAN", "source_net": "10.0.1.0/24", "description": "out"},
            {"uuid": "automatic_wan", "sequence": "1", "enabled": "1", "interface": "wan", "source_net": "10.0.1.0/24", "description": "Auto created rule", "is_automatic": True}],
        "firewall/one_to_one/search_rule": [{"uuid": uuid(9), "sequence": "1", "enabled": "1", "interface": "wan", "external": "192.0.2.5/32", "source_net": "10.0.1.5/32", "description": "one to one"}],
        "firewall/npt/search_rule": [],
    }


BACKUP = """<?xml version="1.0"?>
<opnsense>
  <system><user><name>root</name><password>hash-of-root</password></user></system>
  <filter>
    <rule uuid="r1"><type>pass</type><interface>opt1</interface><ipprotocol>inet</ipprotocol><source><any>1</any></source>
      <destination><address>10.0.1.9</address><port>22</port></destination><descr>old page rule</descr></rule>
    <rule uuid="r2"><type>pass</type><interface>opt1</interface><source><network>opt1</network></source>
      <destination><any>1</any><port>old_ports</port></destination><descr>old page, off</descr><disabled>1</disabled></rule>
  </filter>
  <nat><outbound><mode>MODE</mode>
    <rule><interface>wan</interface><source><network>10.0.1.0/24</network></source><sourceport>500</sourceport><destination><any>1</any></destination>
      <target></target><descr>old outbound</descr></rule></outbound></nat>
  <OpenVPN><prv>vpn-private-key</prv></OpenVPN>
  <OPNsense><Firewall><Alias><aliases><alias><name>web_hosts</name></alias><alias><name>gone_since</name><password>alias-password</password></alias></aliases></Alias></Firewall></OPNsense>
</opnsense>
"""


def section(page, title):
    return page.split(f"## {title}\n", 1)[1].split("\n#", 1)[0]


def line(page, title, words):
    found = [text for text in section(page, title).splitlines() if words in text]
    assert len(found) == 1, (title, words, found)
    return found[0]


class InventoryTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.rows = answers()

    def build(self, backup=True, mode="hybrid"):
        path = self.folder / "config.xml"
        path.write_text(BACKUP.replace("MODE", mode))
        return inventory.build(lambda endpoint: self.rows[endpoint], path if backup else None)

    def test_a_rule_shows_what_it_matches(self):
        page, complete = self.build()
        self.assertTrue(complete)
        self.assertNotIn("Not complete", page)
        self.assertIn("| 1 | yes | Protected | Pass | IPv4 TCP | any | web_hosts port 443 |", line(page, "Filter rules", uuid(1)))
        off = line(page, "Filter rules", uuid(3))
        self.assertIn("| no | Protected | Pass | IPv4 TCP | not 10.0.9.0/24 | any |  | gateway GW2 | a \\| b &#64;someone | off |", off)

    def test_nat_rules_show_where_they_send_traffic(self):
        page, _ = self.build()
        self.assertIn("| WAN | forward | tcp | any | wanip port 2222 | 10.0.1.9 port 22 | passes without a filter rule | ssh forward |", line(page, "Port forwards", uuid(7)))
        self.assertIn("| translate |  | 10.0.1.0/24 | any | the interface's address |", line(page, "Outbound NAT", uuid(8)))
        self.assertIn("| 1:1 |  | 10.0.1.5/32 | any | 192.0.2.5/32 |", line(page, "1:1 NAT and NPTv6", uuid(9)))

    def test_the_backup_gives_what_the_api_leaves_out(self):
        page, _ = self.build()
        self.assertIn("| yes | Protected | pass | IPv4 | any | 10.0.1.9 port 22 |", line(page, "Filter rules from the old rules page", "old page rule"))
        self.assertIn("| no | Protected | pass |  | opt1 | any port old_ports |", line(page, "Filter rules from the old rules page", "old page, off"))
        self.assertIn("10.0.1.0/24 port 500 | any | the interface's address |", line(page, "Outbound NAT from the old page", "old outbound"))
        self.assertIn("doesn't have now: gone_since.", page)
        self.assertNotIn("either the backup is out of date", page)
        self.assertNotIn("Outbound NAT is set to", page)

    def test_a_backup_that_doesnt_match_is_said(self):
        self.rows["firewall/filter/search_rule"] = [r for r in self.rows["firewall/filter/search_rule"] if r["uuid"] != "abc123"]
        page, _ = self.build(mode="automatic")
        self.assertIn("The backup has 1 enabled rules from the old rules page and OPNsense runs 0", page)
        self.assertIn("Outbound NAT is set to automatic: rules on its pages do nothing", page)

    def test_without_a_backup_it_says_what_is_missing(self):
        page, complete = self.build(backup=False)
        self.assertFalse(complete)
        self.assertIn("run it again with a config backup", page)
        self.assertIn("old page rule", section(page, "Filter rules from the old rules page"))

    def test_a_listing_that_cant_be_read_is_said(self):
        def read(endpoint):
            if endpoint == "firewall/alias/search_item":
                raise inventory.NotRead("HTTP 403, the key's user lacks the privilege")
            return self.rows[endpoint]
        page, complete = inventory.build(read)
        self.assertFalse(complete)
        self.assertIn("- aliases: HTTP 403, the key's user lacks the privilege", page)

    def test_the_consoles_and_opnsenses_own_are_apart(self):
        page, _ = self.build()
        cleanup, left_out = page.split("# Left out of the cleanup")
        for words in ("opw db rule r1", "Default deny", "Auto created rule", "| opw_db_1a2b3c | yes", "| bogons |"):
            self.assertNotIn(words, cleanup)
            self.assertIn(words, left_out)

    def test_hints(self):
        page, _ = self.build()
        self.assertIn("| same as web in |", line(page, "Filter rules", "web in again"))
        self.assertIn("| a spike's |", line(page, "Filter rules", "t_scratch1"))
        self.assertIn("| 2 rules | web |  |", line(page, "Aliases", "web_hosts"))
        self.assertIn("| alias outer |", line(page, "Aliases", "| inner | yes"))
        self.assertIn("no rule here uses it", line(page, "Aliases", "| outer | yes"))
        self.assertIn("| 1 rule |", line(page, "Aliases", "old_ports"))  # by the backup's disabled rule alone

    def test_networks(self):
        page, _ = self.build()
        self.assertIn("| opt1 | Protected | vlan01 | 101 | 10.0.1.1/24 | yes |", section(page, "Interfaces"))
        self.assertIn("| wan |  | igb0 |  | DHCP | yes |", section(page, "Interfaces"))
        self.assertIn("| vlan09 | 109 |", section(page, "VLANs with no interface"))
        self.assertIn("| 10.0.1.0/24 | 10.0.1.50-10.0.1.99 | protected |", section(page, "Kea's subnets"))

    def test_no_secret_is_written(self):
        page, _ = self.build()
        self.assertIn("| https://lists.example.com |", line(page, "Aliases", "| feed |"))
        for secret in SECRETS:
            self.assertNotIn(secret, page)

    def test_only_a_urls_host_is_written(self):
        shown = {
            "https://me:pa,ss@h.example/x": "https://h.example", "https://h.example/?ids=1,2&token=T": "https://h.example", "https://h.example:8443/a#T": "https://h.example:8443",
            "https://h.example/?ids=1, 2&token=T": "https://h.example", "https://[2001:db8::1]/T": "https://[2001:db8::1]",
            "https://me:12/T@h.example/x": "(hidden)", "https://me:T/a": "(hidden)", "me:T@h.example": "(hidden)",
        }
        for url, host in shown.items():
            self.assertEqual(host, inventory.alias_content({"type": "urltable", "content": url}), url)
        both = {"type": "urljson", "content": "https://a.example/T,1\nhttps://b.example/T,2"}
        self.assertEqual("https://a.example, https://b.example", inventory.cell(inventory.alias_content(both)))
        self.assertEqual("see https://h.example, or https://i.example.", inventory.cell("see https://me:pa,ss@h.example/x?a=1,2&t=T, or https://i.example/T."))
        self.assertEqual("10.0.1.5, 10.0.1.6", inventory.alias_content({"type": "host", "content": "10.0.1.5\n10.0.1.6"}))

    def test_a_file_that_isnt_a_backup_is_refused(self):
        for content in ("<other/>", "not xml: hash-of-root", '<?xml version="1.0" encoding="no-such"?><opnsense>hash-of-root</opnsense>',
                        '<?xml version="1.0" encoding="utf-7"?><opnsense>hash-of-root</opnsense>'):
            path = self.folder / "other.xml"
            path.write_text(content)
            with self.assertRaises(SystemExit) as stopped:
                inventory.build(lambda endpoint: self.rows[endpoint], path)
            self.assertNotIn("hash-of-root", str(stopped.exception))


class ApiTest(unittest.TestCase):
    """Over HTTPS, to a stand-in OPNsense on this machine."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        cert, key = self.certificate("IP:127.0.0.1")
        self.requests, self.special = [], {}
        test, rows = self, answers()

        self.cut_off = None

        class OPNsense(BaseHTTPRequestHandler):
            def handle_any(self):
                path = self.path.removeprefix("/api/").partition("?")[0]
                test.requests.append((self.command, self.path, dict(self.headers)))
                status, body, headers = test.special.get(path, (200, {"rows": rows.get(path, []), "total": len(rows.get(path, []))}, {}))
                self.send_response(status)
                if path == test.cut_off:
                    self.send_header("Content-Length", "100000")
                for name, content in headers.items():
                    self.send_header(name, content)
                self.end_headers()
                self.wfile.write(json.dumps(body).encode())

            do_GET = do_POST = do_PUT = do_DELETE = handle_any

            def log_message(self, *args):
                pass

        self.serve(OPNsense, cert, key)
        self.handler = OPNsense

    def certificate(self, name):
        cert, key = self.folder / f"{name}.pem", self.folder / f"{name}.key"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=localhost", "-addext", f"subjectAltName={name}",
                        "-keyout", key, "-out", cert], check=True, capture_output=True)
        return cert, key

    def serve(self, handler, cert, key):
        server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, key)
        server.socket = context.wrap_socket(server.socket, server_side=True)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.env = {"OPNSENSE_URL": f"https://127.0.0.1:{server.server_port}", "OPNSENSE_API_KEY": "api-key", "OPNSENSE_API_SECRET": "api-secret", "OPNSENSE_CA": str(cert)}

    def run_it(self, *args, **env):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.dict(os.environ, {**self.env, **env}), mock.patch.object(inventory, "OUT", self.folder / "out"), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            status = inventory.main(list(args))
        files = list((self.folder / "out").iterdir())
        self.assertEqual(1, len(files))
        return status, out.getvalue() + err.getvalue(), files[0]

    def test_it_only_reads_and_writes_one_private_file(self):
        backup = self.folder / "config.xml"
        backup.write_text(BACKUP.replace("MODE", "hybrid"))
        status, printed, file = self.run_it(str(backup))
        self.assertEqual(0, status)
        self.assertEqual({"GET"}, {method for method, _, _ in self.requests})
        self.assertEqual({f"/api/{path}?current=1&rowCount=-1" for path in inventory.READS.values()}, {path for _, path, _ in self.requests})
        self.assertEqual("Basic " + base64.b64encode(b"api-key:api-secret").decode(), self.requests[0][2]["Authorization"])
        self.assertEqual(0o600, stat.S_IMODE(file.stat().st_mode))
        self.assertEqual(0o700, stat.S_IMODE(file.parent.stat().st_mode))
        self.assertIn(str(file), printed)
        for secret in SECRETS:
            self.assertNotIn(secret, file.read_text() + printed)

    def test_answers_it_cant_use(self):
        self.special = {
            "firewall/alias/search_item": (403, {}, {}),
            "firewall/npt/search_rule": (302, {}, {"Location": "/api/elsewhere"}),
            "firewall/filter/search_rule": (200, {"rows": [], "total": 5}, {}),
            "firewall/d_nat/search_rule": (200, ["nothing"], {}),
        }
        status, printed, file = self.run_it()
        page = file.read_text()
        self.assertEqual(1, status)
        self.assertIn("It isn't complete", printed)
        for words in ("aliases: HTTP 403, the key's user lacks the privilege", "NPTv6: HTTP 302", "filter rules: only 0 of 5 came back", "port forwards: the answer had no list of rows"):
            self.assertIn("- " + words, page)
        self.assertNotIn("/api/elsewhere", [path for _, path, _ in self.requests])

    def test_a_certificate_it_doesnt_trust_gets_no_key(self):
        status, _, file = self.run_it(OPNSENSE_CA="")
        self.assertEqual(1, status)
        self.assertIn("certificate", file.read_text())
        self.assertEqual([], self.requests)

    def test_a_certificate_for_another_name_gets_no_key(self):
        self.serve(self.handler, *self.certificate("DNS:other.example"))
        status, _, file = self.run_it()
        self.assertEqual(1, status)
        self.assertIn("certificate is not valid for '127.0.0.1'", file.read_text())
        self.assertEqual([], self.requests)

    def test_no_proxy_is_used(self):
        nowhere = "http://127.0.0.1:1"
        status, _, file = self.run_it(HTTPS_PROXY=nowhere, https_proxy=nowhere, ALL_PROXY=nowhere, all_proxy=nowhere, NO_PROXY="", no_proxy="")
        self.assertEqual(1, status)  # there is no backup
        self.assertNotIn("filter rules:", file.read_text())
        self.assertEqual(len(inventory.READS), len(self.requests))

    def test_an_answer_that_is_cut_off_is_said(self):
        self.cut_off = "firewall/alias/search_item"
        self.special = {"firewall/npt/search_rule": (200, {"rows": [], "total": "many"}, {})}
        status, _, file = self.run_it()
        self.assertEqual(1, status)
        self.assertIn("- aliases: no usable answer (IncompleteRead)", file.read_text())
        self.assertIn("- NPTv6: only 0 of many came back", file.read_text())

    def test_settings_are_checked_first(self):
        not_a_certificate = self.folder / "not-a-certificate.pem"
        not_a_certificate.write_text("nothing")
        for env, words in (({"OPNSENSE_API_KEY": ""}, "Set OPNSENSE_API_KEY first"), ({"OPNSENSE_URL": "http://127.0.0.1"}, "must start with https://"),
                           ({"OPNSENSE_URL": "https://127.0.0.1:port"}, "must start with https://"), ({"OPNSENSE_URL": "https://127.0.0.1:99999"}, "must start with https://"),
                           ({"OPNSENSE_URL": "https://"}, "must start with https://"), ({"OPNSENSE_CA": str(self.folder / "none.pem")}, "OPNSENSE_CA isn't a certificate file"),
                           ({"OPNSENSE_CA": str(not_a_certificate)}, "OPNSENSE_CA isn't a certificate file")):
            with mock.patch.dict(os.environ, {**self.env, **env}), self.assertRaises(SystemExit) as stopped:
                inventory.main([])
            self.assertIn(words, str(stopped.exception))
        self.assertEqual([], self.requests)


if __name__ == "__main__":
    unittest.main()
