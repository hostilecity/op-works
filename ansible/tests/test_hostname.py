"""The hostname a rename gives a server (INSTANCE-RENAME): roles/hostname/files/opw-hostname.py against a folder that stands
in for its root, with the commands it runs answered here. Nothing here touches this machine's own names."""
import contextlib
import importlib.util
import io
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml
from ansible.parsing.dataloader import DataLoader
from ansible.plugins.callback import CallbackBase
from ansible.template import Templar, trust_as_template

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("opw_hostname", ROOT / "roles/hostname/files/opw-hostname.py")
opw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(opw)

# As each image has it, cut to what matters: Debian 13's list is plain names, Ubuntu 26.04's has one with its frequency.
DEBIAN = ["seed_random", "bootcmd", "write_files", "growpart", "resizefs", "disk_setup", "mounts", "set_hostname", "update_hostname", "update_etc_hosts", "ca_certs", "rsyslog", "users_groups", "ssh"]
UBUNTU = ["seed_random", ["growpart", "always"], "mounts", "set_hostname", "update_hostname", ["update_etc_hosts", "once-per-instance"], "ssh"]
HOSTS = "# Your system has configured 'manage_etc_hosts' as True: web-1\n127.0.1.1 web-1-vm.example.net web-1\n127.0.0.1 localhost\n10.0.0.5 web-10 old-web-1 web-1.other\n::1 localhost ip6-localhost\n"
ARGS = ["--name", "shop-1", "--fqdn", "shop-1-vm.example.net", "--old-names", "web-1", "--old-fqdns", "web-1-vm.example.net"]


class Server:
    """A server's files under root, and what its commands answer."""

    def __init__(self, root, modules=DEBIAN, hostname="web-1", hosts=HOSTS):
        self.root, self.hostname, self.refuses, self.sudo, self.resolves = Path(root), hostname, False, "", True
        (self.root / "etc").mkdir()
        (self.root / "etc/hostname").write_text(hostname + "\n")
        (self.root / "etc/hosts").write_text(hosts)
        if modules is not None:
            (self.root / "etc/cloud/cloud.cfg.d").mkdir(parents=True)
            (self.root / "etc/cloud/cloud.cfg").write_text(yaml.safe_dump({"preserve_hostname": False, "cloud_init_modules": modules}))

    def run(self, *argv):
        out, err, code = "", "", 0
        if argv == ("hostname",):
            out = self.hostname + "\n"
        elif argv[:2] == ("hostnamectl", "set-hostname"):
            if self.refuses:
                err, code = "Access denied\n", 1
            else:
                self.hostname = argv[2]
                (self.root / "etc/hostname").write_text(argv[2] + "\n")
        elif argv[:2] == ("getent", "hosts"):
            lines = [line.split() for line in (self.root / "etc/hosts").read_text().splitlines() if not line.startswith("#")]
            out = next((" ".join(line) + "\n" for line in lines if self.resolves and argv[2] in line[1:]), "")
        elif argv[0] == "sudo":
            err = self.sudo
        return subprocess.CompletedProcess(argv, code, out, err)

    def play(self, args=ARGS):
        before, opw.run = opw.run, self.run
        out, err = io.StringIO(), io.StringIO()
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                code = opw.main(args, root=str(self.root))
        finally:
            opw.run = before
        return code, out.getvalue().strip(), err.getvalue().strip()

    def hosts(self):
        return (self.root / "etc/hosts").read_text()

    def keeps(self):
        return yaml.safe_load((self.root / opw.KEEPS).read_text())


class HostnameTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)

    def server(self, **options):
        return Server(self.folder.name, **options)

    def test_renames_and_keeps_it_through_cloud_init(self):
        server = self.server()
        self.assertEqual(server.play(), (0, "changed", ""))
        self.assertEqual(server.hostname, "shop-1")
        self.assertEqual(server.hosts(), HOSTS.replace("127.0.1.1 web-1-vm.example.net web-1\n", "127.0.1.1 shop-1-vm.example.net shop-1\n"))
        self.assertEqual(server.keeps(), {"preserve_hostname": True, "cloud_init_modules": [m for m in DEBIAN if m not in ("update_hostname", "update_etc_hosts")]})
        self.assertEqual((server.root / opw.KEEPS).stat().st_mode & 0o777, 0o644)
        self.assertEqual(list((server.root / "etc").glob(".opw-*")), [])

    def test_ubuntus_modules_with_a_frequency(self):
        server = self.server(modules=UBUNTU)
        self.assertEqual(server.play()[0], 0)
        self.assertEqual(server.keeps()["cloud_init_modules"], ["seed_random", ["growpart", "always"], "mounts", "set_hostname", "ssh"])

    def test_the_last_file_that_sets_the_modules_counts(self):
        server = self.server()
        (server.root / "etc/cloud/cloud.cfg.d/50-image.cfg").write_text("cloud_init_modules: [mounts, update_etc_hosts, custom]\n")
        (server.root / "etc/cloud/cloud.cfg.d/60-broken.cfg").write_text("a: [\n")
        (server.root / "etc/cloud/cloud.cfg.d/70-other.cfg").write_text("datasource_list: [VMware]\n")
        self.assertEqual(server.play()[0], 0)
        self.assertEqual(server.keeps()["cloud_init_modules"], ["mounts", "custom"])
        self.assertEqual(server.play(), (0, "unchanged", ""))

    def test_a_later_file_that_brings_them_back_fails(self):
        server = self.server()
        (server.root / "etc/cloud/cloud.cfg.d/99-zz.cfg").write_text("cloud_init_modules: [update_etc_hosts, mounts]\n")
        code, _, said = server.play()
        self.assertEqual(code, 1)
        self.assertIn("cloud-init would still run update_etc_hosts", said)

    def test_modules_it_doesnt_know_fail_before_anything_changes(self):
        for modules in ({"a": 1}, [], [1]):
            with self.subTest(modules=modules), tempfile.TemporaryDirectory() as folder:
                server = Server(folder, modules=modules)
                code, _, said = server.play()
                self.assertEqual((code, server.hostname, server.hosts()), (1, "web-1", HOSTS))
                self.assertIn("cloud_init_modules", said)

    def test_run_again_changes_nothing_and_finishes_what_was_left(self):
        server = self.server()
        server.refuses = True
        self.assertEqual(server.play(), (1, "", "hostnamectl couldn't set the hostname: Access denied"))
        self.assertIn("shop-1", server.hosts())
        server.refuses = False
        self.assertEqual(server.play()[1], "changed")
        self.assertEqual(server.play()[1], "unchanged")

    def test_every_name_it_had_since_the_last_hostname_that_worked_goes(self):
        server = self.server()
        args = ["--name", "store-1", "--fqdn", "store-1-vm.example.net", "--old-names", "web-1,shop-1", "--old-fqdns", "web-1-vm.example.net,shop-1-vm.example.net"]
        self.assertEqual(server.play(args)[0], 0)
        self.assertEqual([line for line in server.hosts().splitlines() if line.startswith("127.0.1.1")], ["127.0.1.1 store-1-vm.example.net store-1"])
        (server.root / "etc/hosts").write_text("127.0.1.1 shop-1-vm.example.net web-1 shop-1\n")  # a try that stopped halfway
        self.assertEqual(server.play(args)[0], 0)
        self.assertNotRegex(server.hosts(), "web-1|shop-1")

    def test_the_dns_name_kept_stays_in_hosts(self):
        server = self.server()
        args = ["--name", "shop-1", "--fqdn", "web-1-vm.example.net", "--old-names", "web-1", "--old-fqdns", "web-1-vm.example.net"]
        self.assertEqual(server.play(args)[0], 0)
        self.assertIn("127.0.1.1 web-1-vm.example.net shop-1\n", server.hosts())

    def test_a_server_without_cloud_init_with_a_name_of_its_own(self):
        server = self.server(modules=None, hostname="oldbox", hosts="127.0.0.1 localhost\n127.0.1.1\toldbox.lan oldbox # mine\n")
        self.assertEqual(server.play()[0], 0)
        self.assertEqual(server.hosts(), "127.0.0.1 localhost\n127.0.1.1\toldbox.lan shop-1 # mine\n")
        self.assertFalse((server.root / "etc/cloud").exists())

    def test_adds_its_name_where_hosts_has_none(self):
        server = self.server(hosts="127.0.0.1 localhost\n")
        self.assertEqual(server.play()[0], 0)
        self.assertEqual(server.hosts(), "127.0.0.1 localhost\n127.0.1.1 shop-1-vm.example.net shop-1\n")
        (server.root / "etc/hosts").unlink()
        self.assertEqual(server.play()[1], "changed")

    def test_says_what_isnt_right(self):
        server = self.server()
        server.resolves = False
        self.assertEqual(server.play()[2], "the server doesn't resolve its own name, shop-1")
        server.resolves, server.sudo = True, "sudo: unable to resolve host shop-1: Name or service not known\n"
        self.assertIn("sudo says", server.play()[2])
        server.sudo = "sudo: something else\n"
        self.assertEqual(server.play()[0], 0)

    def test_check_finds_each_name_left(self):
        server = self.server()
        args = type("Args", (), {"name": "shop-1", "fqdn": "shop-1-vm.example.net", "old_names": "web-1", "old_fqdns": "web-1-vm.example.net"})
        before, opw.run = opw.run, server.run
        self.addCleanup(setattr, opw, "run", before)
        with self.assertRaisesRegex(opw.Failed, "the hostname is web-1, not shop-1"):
            opw.check(str(server.root), args)
        server.hostname = "shop-1"
        with self.assertRaisesRegex(opw.Failed, "/etc/hostname doesn't say shop-1"):
            opw.check(str(server.root), args)
        (server.root / "etc/hostname").write_text("shop-1\n")
        with self.assertRaisesRegex(opw.Failed, "/etc/hosts still has web-1 and web-1-vm.example.net"):
            opw.check(str(server.root), args)

    def tasks(self):
        return yaml.safe_load((ROOT / "roles/hostname/tasks/main.yml").read_text())

    def template(self, text, **variables):
        return Templar(loader=DataLoader(), variables=variables).template(trust_as_template(text))

    def test_the_play_passes_the_names(self):
        change = next(t for t in self.tasks() if t["name"] == "Change the hostname")
        run = next(t for t in change["block"] if "ansible.builtin.command" in t)
        given = {"hostname_name": "shop-1", "hostname_fqdn": "shop-1-vm.example.net", "hostname_old_names": ["web-1"], "hostname_old_fqdns": ["web-1-vm.example.net"]}
        argv = [self.template(part, **given) for part in run["ansible.builtin.command"]["argv"]]
        copied = next(t for t in change["block"] if "ansible.builtin.copy" in t)["ansible.builtin.copy"]
        self.assertEqual(argv, ["python3", copied["dest"], *ARGS])
        self.assertEqual(change["always"][0]["ansible.builtin.file"], {"path": copied["dest"], "state": "absent"})
        self.assertNotIn("ansible.builtin.script", str(self.tasks()))  # it runs on a terminal, which mixes stderr into stdout
        play = yaml.safe_load((ROOT / "hostname.yml").read_text())[0]
        self.assertEqual([t["name"] for t in play["tasks"] if t.get("tags") == "reach"], ["Reach the instance, with sudo"])

    def said(self, result):
        """The lines Ansible prints for the last task's result, as its default callback does, or None when it passes."""
        say = next(t for t in self.tasks() if t["name"] == "Say why it didn't work")
        self.assertEqual(say["when"], "not ansible_check_mode")
        claim = say["ansible.builtin.assert"]
        self.assertNotIn("quiet", claim)  # a quiet one, and fail, print the result on one line
        if Templar(loader=DataLoader(), variables={"hostname_changed": result}).evaluate_conditional(trust_as_template(claim["that"])):
            return None
        failed = {"_ansible_verbose_always": True, "failed": True, "assertion": claim["that"], "msg": self.template(claim["fail_msg"], hostname_changed=result)}
        return CallbackBase()._dump_results(failed).splitlines()

    def test_the_reason_is_the_scripts_own_on_a_line_the_console_reads(self):
        server = self.server()
        server.refuses = True
        code, out, err = server.play()  # what the command module gives: each stream by itself
        lines = self.said({"rc": code, "stdout": out, "stderr": "a warning\n" + err, "changed": True})
        self.assertIn('"msg": "OP_WORKS_HOSTNAME hostnamectl couldn\'t set the hostname: Access denied"', [line.strip().rstrip(",") for line in lines])
        self.assertIn('"msg": "OP_WORKS_HOSTNAME the script gave no reason"', [line.strip().rstrip(",") for line in self.said({"rc": 1, "stdout": "", "stderr": ""})])
        server.refuses = False
        code, out, err = server.play()
        self.assertIsNone(self.said({"rc": code, "stdout": out, "stderr": err}))


if __name__ == "__main__":
    unittest.main()
