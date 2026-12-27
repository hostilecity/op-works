"""images/spike-ubuntu2604/spike.py (UBI-SPIKE): what it checks first, what it makes and removes, and what it writes for the
issue. The ESXi host, Packer, Terraform, SSH, Ansible, curl and gpg are stand-ins on this machine."""
import contextlib
import hashlib
import importlib.util
import io
import json
import os
import re
import ssl
import stat
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

import yaml

KIT = Path(__file__).resolve().parents[2] / "images/spike-ubuntu2604"
SPEC = importlib.util.spec_from_file_location("ubuntu_spike", KIT / "spike.py")
spike = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(spike)

PASSWORD = "p&ss<word>/of the-host"
OTHERS = {"shop", "spike-ubuntu2604-ffffff"}  # VMs that aren't this run's

# Each stand-in writes its arguments, and what it was given in the environment, to calls.
STANDINS = {
    "packer": """
case $1 in
  version) echo "Packer v${SAYS_PACKER:-1.16.3}" ;;
  init | validate) ;;
  build)
    echo "==> vsphere-iso.ubuntu2604: Uploading packer123.iso to [datastore1] packer_cache..."
    touch "$HOST/packer_cache/packer123.iso" "$HOST/packer_cache/$(basename "$PKR_VAR_iso_path")"
    [ -z "${UPLOAD_CUT:-}" ] || exit 1
    echo "==> vsphere-iso.ubuntu2604: Creating virtual machine..."
    touch "$HOST/vm/$PKR_VAR_vm_name"
    case " ${REFUSES:-} " in *" $PKR_VAR_guest_id "*) echo "==> vsphere-iso.ubuntu2604: error creating VM: A specified parameter was not correct: guestId"; exit 1 ;; esac
    echo "==> vsphere-iso.ubuntu2604: Waiting 10s for boot..."
    echo "==> vsphere-iso.ubuntu2604: signing in to $PKR_VAR_vsphere_server with $PKR_VAR_vsphere_password and $PKR_VAR_build_password"
    [ -z "${PRESS_CTRL_C:-}" ] || { kill -INT "$PPID"; sleep 1; exit 1; }
    [ -z "${INSTALL_FAILS:-}" ] || { echo "==> vsphere-iso.ubuntu2604: error: timeout waiting for IP address"; exit 1; }
    mkdir -p "$PKR_VAR_output_dir"; touch "$PKR_VAR_output_dir/$PKR_VAR_vm_name.ova"
    cp "$FIXTURES/findings.txt" "$FIXTURES/scripts.txt" "$PKR_VAR_findings_dir/"
    rm "$HOST/packer_cache/packer123.iso" "$HOST/vm/$PKR_VAR_vm_name" ;;
esac""",
    "terraform": """
case "$*" in
  version) echo "Terraform v1.17.3" ;;
  *" init "*) for each; do case $each in -backend-config=path=*) echo "${each#-backend-config=path=}" > "$HOST/state" ;; esac; done; touch "$HOST/../lock.hcl" ;;
  *" apply "*) touch "$HOST/vm/$TF_VAR_name" "$(cat "$HOST/state")" ;;
  *" output "*) printf 10.27.0.77 ;;
  *" destroy "*) [ -n "${DESTROY_FAILS:-}" ] && exit 1; rm "$HOST/vm/$TF_VAR_name" ;;
esac""",
    "ssh": """
case "$*" in
  *boot_id*) wc -l < "$HOST/boots" ;;
  *"systemctl reboot"*) echo again >> "$HOST/boots" ;;
  *"sh -s clone"*) cat > /dev/null; cat "$FIXTURES/clone.txt" ;;
  *"sh -s 30"*) cat > /dev/null; echo "FAIL  expected one partition on sda, found 2"; exit 1 ;;
  *archive.ubuntu.com*) [ -z "${SSH_FAILS:-}" ] || { echo "Permission denied (publickey)."; exit 255; }; cat "$FIXTURES/reach.txt" ;;
esac""",
    "ansible-playbook": """printf 'TASK [harden : Good one] ***\\nok: [10.27.0.77]\\n\\nTASK [harden : Set the audit rules] ***\\nfatal: [10.27.0.77]: FAILED! => {}\\n...ignoring\\n'""",
    "curl": """
out=
while [ $# -gt 0 ]; do case $1 in -o) out=$2; shift ;; https:*) url=$1 ;; esac; shift; done
case $url in
  */SHA256SUMS) cat "$FIXTURES/SHA256SUMS" > "$out" ;;
  *.gpg) echo signature > "$out" ;;
  *.iso) printf iso > "$out" ;;
esac""",
    "gpg": """case "$*" in *--verify*) echo "[GNUPG:] ${GPG_SAYS:-VALIDSIG 843938DF228D22F7B3742BC0D94AA3F0EFE21092 2026-08-26}" ;; esac""",
    "gpgconf": "",
    "hdiutil": "",
    "xorriso": "",
}


class Host(BaseHTTPRequestHandler):
    """The parts of ESXi's API the script uses. VMs and datastore files are files in self.server.folder."""
    def log_message(self, *_):
        pass

    def answer(self, body, status=200):
        content = f'<e:Envelope xmlns:e="http://schemas.xmlsoap.org/soap/envelope/"><e:Body><r xmlns="urn:vim25">{body}</r></e:Body></e:Envelope>'.encode()
        self.send_response(status)
        self.send_header("Set-Cookie", 'vmware_soap_session="abc"; Path=/')
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Length", "8")
        self.end_headers()
        self.wfile.write(b"\x89PNG\r\n\x1a\n")

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        folder, asked = self.server.folder, re.search(r'<(\w+) xmlns="urn:vim25">', body)[1]
        self.server.asked.append(asked)
        inside = lambda tag: (re.findall(rf"<{tag}[^>]*>([^<]*)</{tag}>", body) or [""])[-1]  # noqa: E731
        if asked == "RetrieveServiceContent":
            self.answer("<sessionManager>sm</sessionManager><searchIndex>si</searchIndex><propertyCollector>pc</propertyCollector><fileManager>fm</fileManager><about><version>7.0.3</version><build>1</build></about>")
        elif asked == "Login":
            ok = "<password>p&amp;ss&lt;word&gt;/of the-host</password>" in body
            self.answer("" if ok else "<faultstring>Cannot complete login due to an incorrect user name or password.</faultstring>", 200 if ok else 500)
        elif asked == "FindByInventoryPath":
            kind, _, name = inside("inventoryPath").removeprefix("ha-datacenter").strip("/").partition("/")
            there = kind in ("", "datastore") or (kind == "network" and name == "Protected Network") or (kind == "vm" and (folder / "vm" / name).exists())
            self.answer(f"<returnval>{name or 'ha-datacenter'}</returnval>" if there else "")
        elif asked == "RetrievePropertiesEx":
            wanted = inside("pathSet")
            if wanted == "info":
                self.answer(self.server.tasks[inside("obj")])
            else:
                self.answer(f"<val>{ {'summary.freeSpace': self.server.free_gb * 2**30, 'browser': 'br', 'runtime.powerState': 'poweredOn'}[wanted]}</val>")
        else:
            self.answer(f"<returnval>{self.task(asked, inside, folder)}</returnval>")

    def task(self, asked, inside, folder):
        info = "<state>success</state>"
        if asked == "SearchDatastore_Task":
            name = inside("matchPattern")
            info += f"<file><path>{name}</path></file>" if (folder / "packer_cache" / name).exists() else ""
        elif asked == "DeleteDatastoreFile_Task":
            (folder / inside("name").split("] ")[1]).unlink()
        elif asked == "Destroy_Task":
            (folder / "vm" / inside("_this")).unlink()
        self.server.tasks[str(len(self.server.tasks))] = info
        return len(self.server.tasks) - 1


class SpikeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.certificate = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.certificate.cleanup)
        pem = f"{cls.certificate.name}/pem"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-days", "2", "-subj", "/CN=localhost",
                        "-addext", "subjectAltName=DNS:localhost", "-keyout", pem, "-out", f"{pem}.crt"], check=True, capture_output=True)
        cls.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        cls.context.load_cert_chain(f"{pem}.crt", pem)

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.top = Path(folder.name)
        for name in ("bin", "host/vm", "host/packer_cache", "fixtures"):
            (self.top / name).mkdir(parents=True)
        for name in OTHERS:
            (self.top / "host/vm" / name).touch()
        (self.top / "host/packer_cache/debian.iso").touch()
        (self.top / "host/boots").write_text("first\n")
        for name, script in STANDINS.items():
            path = self.top / "bin" / name
            path.write_text(f'#!/bin/sh\necho "{name} $*" >> "$CALLS"\n{script}\n')
            path.chmod(0o755)
        self.fixture("findings.txt", FINDINGS)
        self.fixture("scripts.txt", SCRIPTS)
        self.fixture("clone.txt", CLONE)
        self.fixture("reach.txt", "10.27.0.9 172.18.0.1\n" + "".join(f"ok {name}.ubuntu.com:{port}\n" for name in ("archive", "security") for port in (80, 443)))
        self.sha = hashlib.sha256(b"iso").hexdigest()
        self.fixture("SHA256SUMS", f"{'1' * 64} *ubuntu-26.04-live-server-amd64.iso\n{self.sha} *ubuntu-26.04.1-live-server-amd64.iso\n{'2' * 64} *ubuntu-26.04.1-desktop-amd64.iso\n")

        self.host = ThreadingHTTPServer(("127.0.0.1", 0), Host)
        self.host.socket = self.context.wrap_socket(self.host.socket, server_side=True)
        self.host.folder, self.host.free_gb, self.host.tasks, self.host.asked = self.top / "host", 100, {}, []
        threading.Thread(target=self.host.serve_forever, daemon=True).start()
        self.addCleanup(self.host.server_close)
        self.addCleanup(self.host.shutdown)
        self.out = self.top / "out"
        self.tfvars('vsphere_allow_unverified_ssl = true\n')
        environment = {**{key: value for key, value in os.environ.items() if not key.startswith(("TF_", "PKR_"))}, "PATH": f"{self.top / 'bin'}:{os.environ['PATH']}",
                       "CALLS": str(self.top / "calls"), "HOST": str(self.top / "host"), "FIXTURES": str(self.top / "fixtures")}
        for patch in (mock.patch.object(spike, "OUT", self.out), mock.patch.object(spike, "LOCK", self.top / "lock.hcl"), mock.patch.object(spike, "TFVARS", self.top / "terraform.tfvars"), mock.patch.dict(os.environ, environment, clear=True),
                      mock.patch.object(spike.time, "sleep"), mock.patch.object(spike, "NEED_HERE_GB", 0)):
            patch.start()
            self.addCleanup(patch.stop)

    def tfvars(self, more="", password=PASSWORD):
        (self.top / "terraform.tfvars").write_text(f'vsphere_server = "localhost:{self.host.server_port}"\nvsphere_user   = "root" # the host\'s\nvsphere_password = "{password}"\n{more}')

    def fixture(self, name, content):
        (self.top / "fixtures" / name).write_text(content)

    def step(self, *arguments, code=0):
        said = io.StringIO()
        with contextlib.redirect_stdout(said):
            returned = spike.main(list(arguments))
        self.assertEqual(returned, code, said.getvalue())
        for secret in spike.forms(PASSWORD):
            self.assertNotIn(secret, said.getvalue())
        return said.getvalue()

    def names(self, folder):
        return {path.name for path in (self.top / "host" / folder).iterdir()}

    def run_file(self):
        return json.loads((self.out / "run.json").read_text())

    def calls(self):
        return (self.top / "calls").read_text()

    # --- preflight ---

    def test_preflight_is_ready_and_makes_nothing(self):
        said = self.step("preflight")
        self.assertIn("Ready.", said)
        self.assertIn("Ubuntu 26.04.1, its checksum signed by 843938DF", said)
        self.assertIn("Protected Network reaches archive.ubuntu.com:80", said)
        self.assertNotIn("not sure", said)
        self.assertEqual(self.names("vm"), OTHERS)
        self.assertNotIn("packer build", self.calls())
        self.assertFalse({"Destroy_Task", "PowerOffVM_Task", "DeleteDatastoreFile_Task"} & set(self.host.asked))

    def test_preflight_says_everything_missing_at_once(self):
        self.host.free_gb = 5
        self.fixture("reach.txt", "10.27.0.9\nok archive.ubuntu.com:80\nok archive.ubuntu.com:443\nFAIL security.ubuntu.com:80\nFAIL security.ubuntu.com:443\n")
        with mock.patch.dict(os.environ, SAYS_PACKER="1.9.1"):
            said = self.step("preflight", "--network", "Nowhere", code=1)
        for line in ("packer v1.9.1 is too old", "datastore1 has 5 GB free", "the network Nowhere"):
            self.assertIn(line, said)
        self.assertEqual(len(re.findall("^MISSING", said, re.M)), 3)
        self.assertIn("not sure whether Nowhere reaches", said)  # the VM looked from is on another network

    def test_preflight_refuses_a_network_that_cannot_reach_the_archive(self):
        self.fixture("reach.txt", "10.27.0.9\nok archive.ubuntu.com:80\nFAIL security.ubuntu.com:80\n")
        self.assertIn("MISSING  Protected Network doesn't reach security.ubuntu.com:80", self.step("preflight", code=1))

    def test_preflight_needs_ssh_into_the_network(self):
        with mock.patch.dict(os.environ, SSH_FAILS="1"):
            self.assertIn("MISSING  SSH to engineer@lb.hostilecity.net, on Protected Network, where the build's VMs will be: Permission denied (publickey).", self.step("preflight", code=1))
            self.assertIn("not sure whether Elsewhere reaches", self.step("clean") + self.step("preflight", "--network", "Elsewhere", code=1))

    def test_preflight_would_rather_have_xorriso(self):
        which = spike.shutil.which
        with mock.patch.object(spike.shutil, "which", lambda name: None if name in ("xorriso", "mkisofs") else which(name)):
            self.assertIn("not sure whether Ubuntu's installer finds its answers on a CD that hdiutil makes", self.step("preflight"))

    def test_an_iso_that_is_not_the_one_the_checksum_is_for_is_never_used(self):
        self.fixture("SHA256SUMS", f"{'1' * 64} *ubuntu-26.04.1-live-server-amd64.iso\n")
        self.assertIn("isn't the one Ubuntu's checksum is for, so it was deleted", self.step("build", code=1))
        self.assertNotIn("packer build", self.calls())
        self.assertEqual([path.name for path in self.out.iterdir() if path.suffix in (".iso", ".part")], [])

    def test_preflight_is_not_sure_from_a_vm_elsewhere(self):
        self.fixture("reach.txt", "10.99.0.9\nok archive.ubuntu.com:80\nok security.ubuntu.com:80\n")
        self.assertIn("isn't known to be on it", self.step("preflight"))

    def test_preflight_says_what_the_host_refuses(self):
        self.tfvars("vsphere_allow_unverified_ssl = true\n", password="wrong")
        self.assertIn("incorrect user name or password", self.step("preflight", code=1))
        self.tfvars()
        self.assertIn("doesn't trust the ESXi host's certificate", self.step("preflight", code=1))
        self.assertIn("Ready.", self.step("preflight", "--insecure"))
        (self.top / "terraform.tfvars").unlink()
        self.assertIn("vsphere_server, vsphere_user, vsphere_password", self.step("preflight", code=1))

    def test_a_checksum_list_that_is_not_ubuntus_stops_it(self):
        with mock.patch.dict(os.environ, GPG_SAYS="VALIDSIG " + "A" * 40 + " x"):
            self.assertIn("isn't signed by Ubuntu's key", self.step("build", code=1))
        self.assertNotIn("packer build", self.calls())

    # --- the session ---

    def test_a_whole_session_leaves_nothing_behind(self):
        self.assertIn("guest ID ubuntu64Guest", self.step("build"))
        run = self.run_file()
        self.assertRegex(run["vm"], r"\Aspike-ubuntu2604-[0-9a-f]{6}\Z")
        self.assertEqual(self.names("packer_cache"), {"debian.iso", run["iso"]})
        self.step("clone")
        self.assertIn(run["clone"], self.names("vm"))
        self.step("check")
        self.step("collect")
        answers = (self.out / "answers.txt").read_text()
        for line in ("ubuntu64Guest works", "component-minisign: universe", "password-hash: bcrypt", "1 tasks failed: harden : Set the audit rules", "it came back with the same address",
                     "the clone's machine-id is its own", "the clone's host-key is the SAME", "expected one partition on sda, found 2", "Got as far as: check"):
            self.assertIn(line, answers)
        self.assertTrue(spike.LOCK.exists())
        said = self.step("clean")
        self.assertIn("Terraform removed the clone.", said)
        self.assertFalse(spike.LOCK.exists())
        self.assertEqual(self.names("vm"), OTHERS)
        self.assertEqual(self.names("packer_cache"), {"debian.iso"})
        self.assertEqual({path.name for path in self.out.iterdir()}, {"answers.txt", "lock"})
        self.assertIn("Nothing to clean.", self.step("clean"))

    def test_secrets_stay_out_of_files_and_arguments(self):
        for step in ("build", "clone", "check", "collect"):
            self.step(step)
        self.assertNotIn(PASSWORD, self.calls())
        build_log = (self.out / "build-1.log").read_text()
        self.assertIn("signing in to *** with *** and ***", build_log)
        for path in self.out.rglob("*"):
            if path.is_file():
                self.assertNotIn(PASSWORD, path.read_text(errors="replace"), path)
                self.assertFalse(path.stat().st_mode & (stat.S_IRWXG | stat.S_IRWXO) and path.name in ("key", "run.json", "answers.txt", "build-1.log"), path)

    def test_the_answers_are_safe_to_post(self):
        for step in ("build", "clone", "check", "collect"):
            self.step(step)
        answers = (self.out / "answers.txt").read_text()
        for private in ("10.27.0.77", "00:0c:29:ab:cd:ef", "fe80::20c:29ff:feab:cdef", "$6$salt$hash", "AAAAC3Nz", "0123456789abcdef0123456789abcdef", "2856bbff-917e", "localhost:", "@someone\n```"):
            self.assertNotIn(private, answers)
        self.assertIn("ntp-bootstrap.ubuntu.com", answers)
        self.assertLess(len(answers), 65536)
        self.assertTrue(answers.startswith("```text\n") and answers.endswith("\n```\n"))
        self.assertEqual(answers.count("```"), 2)

    def test_the_password_is_hidden_however_it_is_written(self):
        self.step("build")
        written = [PASSWORD, "p&amp;ss&lt;word&gt;/of the-host", r"p\u0026ss\u003cword\u003e/of the-host", "p%26ss%3Cword%3E%2Fof%20the-host", "p%26ss%3Cword%3E/of%20the-host", "p%26ss%3Cword%3E%2Fof+the-host"]
        content = spike.scrub("\n".join([*written, "at 10.27.0.77.example.net", "vm-10.27.0.78_x", "host.10.27.0.79"]), spike.Settings())
        self.assertEqual(content.splitlines(), ["***"] * len(written) + ["at <address>.example.net", "vm-<address>_x", "host.<address>"])

    def test_ubuntus_package_versions_stay(self):
        self.step("build")
        self.assertEqual(spike.scrub("openssl 3.5.5-1ubuntu0.26.04.1 7.0.0-10.10", spike.Settings()), "openssl 3.5.5-1ubuntu0.26.04.1 7.0.0-10.10")

    def test_nothing_is_written_when_something_private_is_left(self):
        self.step("build")
        for left in (PASSWORD, "10.27.0.77", "00:0c:29:ab:cd:ef"):
            with mock.patch.object(spike, "scrub", lambda content, settings, left=left: f"{content.splitlines()[0]} {left}"):
                self.assertIn("so none were written", self.step("collect", code=1))
            self.assertFalse((self.out / "answers.txt").exists())

    def test_long_output_is_cut_to_what_a_comment_holds(self):
        self.fixture("findings.txt", "".join(f"### part {n}\n" + "x" * 290 + "\n" + ("y" * 290 + "\n") * 100 for n in range(20)))
        self.step("build")
        self.step("collect")
        self.assertLess(len((self.out / "answers.txt").read_text()), 65536)

    # --- what can go wrong ---

    def test_a_refused_guest_id_is_recorded_and_the_next_one_tried(self):
        with mock.patch.dict(os.environ, REFUSES="ubuntu64Guest"):
            self.step("build")
        run = self.run_file()
        self.assertEqual(run["guest_id"], "otherLinux64Guest")
        self.assertRegex(run["guest_ids"][0], "ubuntu64Guest refused: .*guestId")
        self.step("collect")
        self.assertIn("otherLinux64Guest works", (self.out / "answers.txt").read_text())

    def test_no_guest_id_taken(self):
        with mock.patch.dict(os.environ, REFUSES=" ".join(spike.GUEST_IDS)):
            self.assertIn("took none of the guest IDs", self.step("build", code=1))
        self.step("clean")
        self.assertEqual(self.names("vm"), OTHERS)

    def test_an_install_that_fails_is_not_taken_for_a_guest_id(self):
        with mock.patch.dict(os.environ, INSTALL_FAILS="1"):
            self.step("build", code=1)
        self.assertEqual(self.calls().count("packer build"), 1)
        self.step("collect")
        self.assertIn("the build stopped: ", (self.out / "answers.txt").read_text())
        self.step("clean")
        self.assertEqual(self.names("packer_cache"), {"debian.iso"})  # its CD too
        self.assertEqual(self.names("vm"), OTHERS)

    def test_ctrl_c_ends_the_build_and_tries_no_other_guest_id(self):
        with mock.patch.dict(os.environ, PRESS_CTRL_C="1", REFUSES=""):
            self.assertIn("Stopped.", self.step("build", code=130))
        self.assertEqual(self.calls().count("packer build"), 1)
        self.step("clean")
        self.assertEqual(self.names("vm"), OTHERS)

    def test_an_upload_cut_short_is_not_used_again(self):
        with mock.patch.dict(os.environ, UPLOAD_CUT="1"):
            self.step("build", code=1)
        iso = self.run_file()["iso"]
        self.host.asked.clear()
        self.assertIn(iso, self.names("packer_cache"))
        self.step("build")
        self.assertIn("DeleteDatastoreFile_Task", self.host.asked)

    def test_clean_removes_a_clone_terraform_could_not(self):
        self.step("build")
        self.step("clone")
        with mock.patch.dict(os.environ, DESTROY_FAILS="1"):
            self.assertIn("removing it by its name", self.step("clean"))
        self.assertEqual(self.names("vm"), OTHERS)

    def test_steps_out_of_order_say_what_comes_first(self):
        self.assertIn("Run ./spike.py build first", self.step("clone", code=1))
        self.assertIn("Run ./spike.py clone first", self.step("check", code=1))
        self.assertIn("nothing to collect", self.step("collect", code=1))

    def test_one_step_at_a_time(self):
        self.out.mkdir()
        with open(self.out / "lock", "w") as lock:
            spike.fcntl.flock(lock, spike.fcntl.LOCK_EX)
            self.assertIn("Another step is running", self.step("preflight", code=1))

    def test_terraform_and_packer_get_nothing_from_the_shell(self):
        with mock.patch.dict(os.environ, {"TF_WORKSPACE": "prod", "TF_LOG": "TRACE", "PACKER_LOG": "1", "PKR_VAR_vm_name": "shop", "TF_CLI_ARGS_destroy": "-state=other"}):
            self.step("build")
            run, settings = spike.Run(), spike.Settings()
            for given in (spike.packer_env(run, settings), spike.terraform_env(run, settings)):
                self.assertFalse({"TF_WORKSPACE", "TF_LOG", "PACKER_LOG", "TF_CLI_ARGS_destroy"} & set(given))
            self.assertEqual(spike.packer_env(run, settings)["PKR_VAR_vm_name"], run["vm"])


class CiTest(unittest.TestCase):
    """images/spike-ubuntu2604/ci.py: only what needs no VM. The Ubuntu spike workflow runs the rest."""
    @classmethod
    def setUpClass(cls):
        with mock.patch.dict(sys.modules, spike=spike):
            spec = importlib.util.spec_from_file_location("ubuntu_spike_ci", KIT / "ci.py")
            cls.ci = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(cls.ci)

    def typed(self, *arguments):
        names = {name: key for key, name in self.ci.KEYS.items()} | {"ret": "\n"}
        steps = self.ci.boot_command(*arguments)
        return [wait for wait, _ in steps], "".join(names[key] for _, keys in steps for key in keys)

    def test_it_types_the_templates_own_boot_command(self):
        waits, line = self.typed()
        self.assertEqual(waits, [10, 5, 10, 15])
        self.assertEqual(line, "clinux /casper/vmlinuz autoinstall ipv6.disable=1 systemd.mask=open-vm-tools.service systemd.mask=ssh.service systemd.mask=ssh.socket 'spike=a;b' ---\ninitrd /casper/initrd\nboot\n")

    def test_it_types_the_images_own_boot_command_over_http(self):
        url = "http://192.0.2.1:40123/0123456789abcdef0123456789abcdef/"
        waits, line = self.typed(url)
        self.assertEqual(waits, [10, 5, 10, 15])
        self.assertEqual(line, f"clinux /casper/vmlinuz autoinstall ipv6.disable=1 systemd.mask=open-vm-tools.service systemd.mask=ssh.service systemd.mask=ssh.socket 'ds=nocloud;s={url}' ---\ninitrd /casper/initrd\nboot\n")

    def test_it_answers_the_installer_with_the_images_own_autoinstall_and_a_key(self):
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(self.ci, "OUT", Path(folder)), mock.patch.dict(sys.modules, crypt=mock.Mock(crypt=lambda _, salt: salt + "h" * 40)):
            Path(folder, "key.pub").write_text("ssh-ed25519 AAAA build\n")
            given = yaml.safe_load((self.ci.user_data("secret", "http") / "user-data").read_text())["autoinstall"]
        self.assertTrue(given["identity"].pop("password").startswith("$6$"))
        self.assertEqual(given["ssh"].pop("authorized-keys"), ["ssh-ed25519 AAAA build"])
        own = yaml.safe_load((KIT.parent / "ubuntu2604/http/user-data.pkrtpl").read_text())["autoinstall"]
        self.assertEqual(own["identity"].pop("password"), "${build_password_hash}")
        self.assertEqual(given, own)

    def test_it_looks_only_for_answers_that_it_asks_for(self):
        asked = {name for _, names in [*spike.QUESTIONS, self.ci.QUESTION, self.ci.SERVICES] for name in names}
        self.assertEqual(set(self.ci.WANTED) - asked, set())

    def test_the_images_template_takes_nothing_else_from_the_spikes(self):
        """What both must say the same: the machine that CI's stands in for, and how long an install may take."""
        own, spikes = [(KIT.parent / path).read_text() for path in ("ubuntu2604/ubuntu2604.pkr.hcl", "spike-ubuntu2604/ubuntu2604-spike.pkr.hcl")]
        for setting in ("firmware", "CPUs", "RAM", "disk_controller_type", "network_card", "ip_wait_timeout", "ssh_timeout", "ssh_handshake_attempts", "boot_wait"):
            found = [re.search(rf"^ +{setting} += ([^#\n]*?) *(?:#.*)?$", text, re.M)[1] for text in (own, spikes)]
            self.assertEqual(found[0], found[1], setting)
        self.assertRegex(own, r'variable "disk_gb" \{[^}]*default     = 15\n')

    def test_it_never_changes_the_network_of_anything_but_a_runner(self):
        with mock.patch.dict(os.environ, GITHUB_ACTIONS=""), mock.patch.object(self.ci, "sudo") as sudo, self.assertRaises(spike.Stop):
            self.ci.network()
        sudo.assert_not_called()


class GuestTest(unittest.TestCase):
    def test_the_component_a_package_comes_from(self):
        script = re.search(r"^component\(\).*$", (KIT / "guest.sh").read_text(), re.M)[0]
        with tempfile.TemporaryDirectory() as folder:
            Path(folder, "apt-cache").write_text("#!/bin/sh\ncat <<'X'\nminisign:\n  Candidate: 0.12-1\n     0.12-1 500\n        500 http://archive.ubuntu.com/ubuntu resolute/universe amd64 Packages\nX\n")
            Path(folder, "apt-cache").chmod(0o755)
            said = subprocess.run(["sh", "-c", f"{script}\ncomponent minisign"], env={"PATH": f"{folder}:{os.environ['PATH']}"}, capture_output=True, text=True, check=True).stdout
        self.assertEqual(said, "universe\n")

    def test_every_answer_the_script_lists_is_one_the_guest_gives(self):
        guest = (KIT / "guest.sh").read_text()
        given = set(re.findall(r'\bfact "?([\w.-]+)"? ', guest)) | set(re.findall(r'\bscript ([\w.]+)$', guest, re.M))
        given |= {f"{where}-{what}" for where in ("build", "image", "clone") for what in re.findall(r'fact "\$1-([\w-]+)"', guest)}
        given |= {f"component-{package}" for package in ("minisign", "age", "jq")}
        given |= set(re.findall(r'"fact ([\w-]+):', (KIT / "spike.py").read_text())) | set(re.findall(r'f"fact ([\w-]+):', (KIT / "spike.py").read_text()))
        self.assertEqual({name for _, names in spike.QUESTIONS for name in names} - given, set())


FINDINGS = """fact os: Ubuntu 26.04.1 LTS
fact component-minisign: universe
fact time-servers: ntp-bootstrap.ubuntu.com
fact build-machine-id: 1a2b3c4d
fact build-host-key: 99999999
### build netplan
network: {ethernets: {ens192: {match: {macaddress: "00:0c:29:ab:cd:ef"}, addresses: [10.27.0.77/24, "fe80::20c:29ff:feab:cdef/64"]}}}
password: $6$salt$hash
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIabc someone@somewhere
machine 0123456789abcdef0123456789abcdef disk 2856bbff-917e-43ee-a89d-5f36ae067a00
@someone
```
"""
SCRIPTS = "fact password-hash: bcrypt, as Packer makes it, lets the user in\nfact base.sh: ran to its end\n"
CLONE = "fact clone-machine-id: 5e6f7a8b\nfact clone-host-key: 99999999\nfact clone-interface: ens192\n"

if __name__ == "__main__":
    unittest.main()
