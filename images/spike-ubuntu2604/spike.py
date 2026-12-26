#!/usr/bin/env python3
"""UBI-SPIKE (#163): builds Ubuntu 26.04 by hand on the ESXi host, deploys one clone and writes down what it finds.
docs/runbooks/ubuntu-spike.md: the hand run is dropped, and ci.py uses parts of this.

  ./spike.py preflight   what is missing, before anything is made
  ./spike.py build       the image
  ./spike.py clone       a throwaway VM from it
  ./spike.py check       what the clone is like, also after a restart and the hardening role
  ./spike.py collect     out/answers.txt, for the issue
  ./spike.py clean       removes what the above made, by the names it recorded

Everything it makes here is in out/, which git ignores, with Terraform state of its own. Credentials come from TF_VAR_*
or tf-config/terraform.tfvars and reach Packer and Terraform in the environment only."""
import argparse
import base64
import contextlib
import datetime
import fcntl
import getpass
import hashlib
import http.client
import json
import os
import re
import secrets
import select
import shutil
import signal
import ssl
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET
from pathlib import Path
from urllib.parse import quote, quote_plus
from xml.sax.saxutils import escape

KIT = Path(__file__).resolve().parent
REPO = KIT.parents[1]
OUT = KIT / "out"
LOCK = KIT / "clone" / ".terraform.lock.hcl"  # terraform init writes it there
TFVARS = REPO / "tf-config" / "terraform.tfvars"
RELEASES = "https://releases.ubuntu.com/26.04"
# "Ubuntu CD Image Automatic Signing Key (2012)", as Ubuntu's page on verifying a download gives it.
SIGNING_KEY = "843938DF228D22F7B3742BC0D94AA3F0EFE21092"
KEYRING = REPO / "images" / "keys" / "ubuntu-cdimage.gpg"
GUEST_IDS = ["ubuntu64Guest", "otherLinux64Guest", "debian11_64Guest"]  # OQ-11, in this order
DATASTORE = "datastore1"
NETWORK = "Protected Network"
NETWORK_ADDRESSES = "10.27.0."  # NETWORK's /24
CLONE_DISK_GB = 30
NEED_DATASTORE_GB = 25
NEED_HERE_GB = 15
ANSWERS_LIMIT = 60000  # a GitHub comment holds 65,536 characters
SECTION_LINES = 45
SCREEN_EVERY = 60
TASK_WAIT = 600


class Stop(Exception):
    """What ends a step, in words for the person running it."""


def say(text=""):
    print(text, flush=True)


def now():
    return datetime.datetime.now().strftime("%H:%M")


# --- settings and what this run recorded ---

def tfvars(path):
    """The plain name = "value" and name = true|false lines of a tfvars file."""
    values = {}
    if path.is_file():
        for line in path.read_text().splitlines():
            found = re.match(r'\s*(\w+)\s*=\s*(?:"((?:[^"\\]|\\.)*)"|(true|false))\s*(?:#.*|//.*)?$', line)
            if found:
                values[found[1]] = found[3] or re.sub(r"\\(.)", r"\1", found[2].replace("$${", "${"))
    return values


class Settings:
    def __init__(self, insecure=False):
        given = {**tfvars(TFVARS), **{key[7:]: value for key, value in os.environ.items() if key.startswith("TF_VAR_") and value}}
        self.server = given.get("vsphere_server", "")
        self.user = given.get("vsphere_user", "")
        self.password = given.get("vsphere_password", "")
        self.insecure = insecure or given.get("vsphere_allow_unverified_ssl") == "true"

    def missing(self):
        return [f"vsphere_{name}" for name in ("server", "user", "password") if not getattr(self, name)]


class Run:
    """out/run.json: this run's names and how far it got. Each name is written down before the thing is made."""
    def __init__(self):
        self.path = OUT / "run.json"
        self.data = json.loads(self.path.read_text()) if self.path.is_file() else {}

    def __getitem__(self, key):
        return self.data.get(key)

    def save(self, **values):
        self.data.update(values)
        new = self.path.with_suffix(".new")
        new.write_text(json.dumps(self.data, indent=2) + "\n")
        new.chmod(0o600)
        new.replace(self.path)

    def start(self, network):
        if self["id"]:
            if network and network != self["network"]:
                raise Stop(f"This run is on {self['network']}. Run ./spike.py clean first to change its network.")
            return
        name = f"spike-ubuntu2604-{secrets.token_hex(3)}"
        self.save(id=name, vm=name, clone=f"{name}-clone", iso=f"{name}.iso", cds=[], network=network or NETWORK, datastore=DATASTORE, started=datetime.date.today().isoformat())

    def need(self, key, step):
        if not self[key]:
            raise Stop(f"Run ./spike.py {step} first.")


# --- the ESXi host, over its own API (/sdk) ---

class Refused(Stop):
    """The host answered with a fault: it did not do it."""


def local(element):
    return element.tag.rsplit("}", 1)[-1]


def every(root, name):
    return [element for element in root.iter() if local(element) == name]


def text(root, name):
    found = every(root, name)
    return (found[0].text or "") if found else None


class Esxi:
    def __init__(self, settings):
        self.settings = settings
        self.cookie = None
        self.context = ssl.create_default_context()
        if settings.insecure:
            self.context.check_hostname = False
            self.context.verify_mode = ssl.CERT_NONE

    def __enter__(self):
        self.content = self.soap('<RetrieveServiceContent xmlns="urn:vim25"><_this type="ServiceInstance">ServiceInstance</_this></RetrieveServiceContent>')
        self.soap(f'<Login xmlns="urn:vim25"><_this type="SessionManager">{escape(text(self.content, "sessionManager"))}</_this>'
                  f"<userName>{escape(self.settings.user)}</userName><password>{escape(self.settings.password)}</password></Login>")
        return self

    def __exit__(self, *_):
        with contextlib.suppress(Exception):
            self.soap(f'<Logout xmlns="urn:vim25"><_this type="SessionManager">{escape(text(self.content, "sessionManager"))}</_this></Logout>')

    def request(self, method, path, body=None, headers=None):
        host, _, port = self.settings.server.partition(":")
        connection = http.client.HTTPSConnection(host, int(port or 443), timeout=30, context=self.context)
        try:
            connection.request(method, path, body=body, headers=headers or {})
            answer = connection.getresponse()
            return answer.status, answer.headers, answer.read()
        except ssl.SSLCertVerificationError as error:
            raise Stop(f"This Mac doesn't trust the ESXi host's certificate ({error.verify_message}). If you expect that, add --insecure.") from None
        except (OSError, http.client.HTTPException) as error:
            raise Stop(f"The ESXi host doesn't answer ({type(error).__name__}). Is the VPN on?") from None
        finally:
            connection.close()

    def soap(self, body):
        headers = {"Content-Type": "text/xml; charset=utf-8", "SOAPAction": "urn:vim25/6.5"}
        if self.cookie:
            headers["Cookie"] = self.cookie
        envelope = ('<?xml version="1.0" encoding="UTF-8"?><soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/" '
                    f'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><soapenv:Body>{body}</soapenv:Body></soapenv:Envelope>')
        status, answered, content = self.request("POST", "/sdk", envelope.encode(), headers)
        cookie = re.search(r'vmware_soap_session="?[^";]+"?', answered.get("Set-Cookie") or "")
        self.cookie = cookie[0] if cookie else self.cookie
        try:
            root = ET.fromstring(content)
        except ET.ParseError:
            raise Stop(f"The ESXi host's answer can't be read (HTTP {status}).") from None
        if status != 200:
            raise Refused(f"The ESXi host refused: {text(root, 'faultstring') or f'HTTP {status}'}")
        return root

    def call(self, method, kind, target, inside=""):
        return self.soap(f'<{method} xmlns="urn:vim25"><_this type="{kind}">{escape(target)}</_this>{inside}</{method}>')

    def find(self, path):
        return text(self.call("FindByInventoryPath", "SearchIndex", text(self.content, "searchIndex"), f"<inventoryPath>{escape(path)}</inventoryPath>"), "returnval")

    def vm(self, name):
        return self.find(f"ha-datacenter/vm/{name}")

    def read(self, kind, target, *paths):
        return self.call("RetrievePropertiesEx", "PropertyCollector", text(self.content, "propertyCollector"),
                         f"<specSet><propSet><type>{kind}</type>{''.join(f'<pathSet>{path}</pathSet>' for path in paths)}</propSet>"
                         f'<objectSet><obj type="{kind}">{escape(target)}</obj></objectSet></specSet><options/>')

    def wait(self, answer):
        task, until = text(answer, "returnval"), time.monotonic() + TASK_WAIT
        while time.monotonic() < until:
            info = self.read("Task", task, "info")
            state = text(info, "state")
            if state == "success":
                return info
            if state == "error":
                raise Refused(f"The ESXi host's task failed: {text(info, 'localizedMessage') or 'no reason given'}")
            time.sleep(1)
        raise Stop("The ESXi host's task didn't finish.")

    def datastore(self):
        found = self.find(f"ha-datacenter/datastore/{DATASTORE}")
        if not found:
            raise Stop(f"The ESXi host has no datastore {DATASTORE}.")
        return found

    def free_gb(self):
        return int(text(self.read("Datastore", self.datastore(), "summary.freeSpace"), "val")) // 2**30

    def has_file(self, folder, name):
        browser = text(self.read("Datastore", self.datastore(), "browser"), "val")
        try:
            info = self.wait(self.call("SearchDatastore_Task", "HostDatastoreBrowser", browser,
                                       f"<datastorePath>[{DATASTORE}] {escape(folder)}</datastorePath><searchSpec><matchPattern>{escape(name)}</matchPattern></searchSpec>"))
        except Refused as error:
            if "not found" in str(error) or "No such" in str(error):
                return False  # no such folder
            raise
        return name in [element.text for element in every(info, "path")]

    def delete_file(self, folder, name):
        """Whether there was one to delete."""
        if not self.has_file(folder, name):
            return False
        self.wait(self.call("DeleteDatastoreFile_Task", "FileManager", text(self.content, "fileManager"),
                            f'<name>[{DATASTORE}] {escape(folder)}/{escape(name)}</name><datacenter type="Datacenter">{escape(self.find("ha-datacenter"))}</datacenter>'))
        return True

    def delete_vm(self, name):
        """Whether there was one to delete."""
        vm = self.vm(name)
        if not vm:
            return False
        if text(self.read("VirtualMachine", vm, "runtime.powerState"), "val") == "poweredOn":
            self.wait(self.call("PowerOffVM_Task", "VirtualMachine", vm))
        self.wait(self.call("Destroy_Task", "VirtualMachine", vm))
        return True


def screenshot(settings, vm_name, name):
    """The VM's console as a picture in out/screens/, when the host gives one."""
    with contextlib.suppress(Exception):
        with Esxi(settings) as host:
            vm = host.vm(vm_name)
            if not vm:
                return
            login = base64.b64encode(f"{settings.user}:{settings.password}".encode()).decode()
            status, _, picture = host.request("GET", f"/screen?id={vm}", headers={"Authorization": f"Basic {login}"})
        if status == 200 and picture.startswith(b"\x89PNG"):
            folder = OUT / "screens"
            folder.mkdir(exist_ok=True)
            (folder / f"{name}.png").write_bytes(picture)


# --- running other programs ---

def clean_env(**more):
    """This shell's environment without settings that would change what Packer, Terraform or Ansible do, or log secrets."""
    kept = {key: value for key, value in os.environ.items() if not re.match(r"(TF_|PKR_|PACKER_|ANSIBLE_)", key)}
    return {**kept, "CHECKPOINT_DISABLE": "1", **more}


def output(*command, timeout=60, env=None, **options):
    """A command's exit code and everything it said."""
    try:
        done = subprocess.run([str(part) for part in command], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=options.pop("stdin", subprocess.DEVNULL),
                              timeout=timeout, env=env or clean_env(), errors="replace", text=True, **options)
        return done.returncode, done.stdout
    except FileNotFoundError:
        return 127, f"{command[0]} isn't installed"
    except subprocess.TimeoutExpired:
        return 124, f"{command[0]} didn't finish in {timeout} seconds"


def hide(line, hidden):
    for value in hidden:
        line = line.replace(value, "***")
    return line


def read_lines(stream, hidden, record, each, every_minute):
    rest, last, data = b"", time.monotonic(), True
    while data:
        if select.select([stream], [], [], 5)[0]:
            data = os.read(stream, 65536)
            *lines, rest = (rest + data).split(b"\n") if data else [*filter(None, [rest]), b""]
            for line in lines:
                line = hide(line.decode(errors="replace").rstrip("\r"), hidden)
                say(line)
                record.write(line + "\n")
                record.flush()
                each(line)
        if data and time.monotonic() - last > SCREEN_EVERY:
            every_minute()
            last = time.monotonic()


def follow(command, log, env, hidden, each=lambda line: None, every_minute=lambda: None, cwd=KIT):
    """Runs a command to its end, with its output, secrets hidden, on the screen and in the log. Ctrl-C reaches the command
    itself, which then tidies up: this waits for that, then ends the step."""
    stopped = []

    def stop(*_):
        stopped.append(True)
        say("Stopping: wait while it tidies up.")

    before = signal.signal(signal.SIGINT, stop)
    try:
        with open(log, "w") as record:
            os.chmod(log, 0o600)
            child = subprocess.Popen([str(part) for part in command], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, env=env, cwd=cwd)
            with child.stdout:
                read_lines(child.stdout.fileno(), hidden, record, each, every_minute)
            code = child.wait()
    finally:
        signal.signal(signal.SIGINT, before)
    if stopped:
        raise KeyboardInterrupt
    return code


def packer_env(run, settings, **more):
    values = {"vsphere_server": settings.server, "vsphere_user": settings.user, "vsphere_password": settings.password, "insecure_connection": str(settings.insecure).lower(),
              "vm_name": run["vm"], "network": run["network"], "datastore": run["datastore"], "ubuntu_version": run["version"], "iso_checksum": run["sha256"], "iso_path": OUT / run["iso"],
              "ssh_public_key": (OUT / "key.pub").read_text().strip(), "ssh_private_key_file": OUT / "key", "output_dir": OUT / "image", "findings_dir": OUT, **more}
    return clean_env(PACKER_PLUGIN_PATH=str(OUT / "plugins"), PACKER_CACHE_DIR=str(OUT / "cache"), PACKER_NO_COLOR="1", **{f"PKR_VAR_{key}": str(value) for key, value in values.items()})


def terraform_env(run, settings):
    values = {"vsphere_server": settings.server, "vsphere_user": settings.user, "vsphere_password": settings.password, "vsphere_allow_unverified_ssl": str(settings.insecure).lower(),
              "name": run["clone"], "network": run["network"], "guest_id": run["guest_id"], "image_ovf": OUT / "image" / f"{run['vm']}.ova", "ssh_public_key": (OUT / "key.pub").read_text().strip(), "disk_gb": CLONE_DISK_GB}
    return clean_env(TF_DATA_DIR=str(OUT / "terraform"), TF_IN_AUTOMATION="1", **{f"TF_VAR_{key}": str(value) for key, value in values.items()})


def terraform(*arguments):
    return ["terraform", f"-chdir={KIT / 'clone'}", *arguments]


def ssh(run, *command, script=None, timeout=120, user="engineer", options=()):
    arguments = ["ssh", "-F", "none", "-i", OUT / "key", "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
                 "-o", "StrictHostKeyChecking=accept-new", "-o", f"UserKnownHostsFile={OUT / 'known_hosts'}", *options, f"{user}@{run['address']}", *command]
    if script:
        with open(script) as opened:
            return output(*arguments, timeout=timeout, stdin=opened)
    return output(*arguments, timeout=timeout)


# --- preflight ---

class Findings:
    def __init__(self):
        self.failed = False

    def ok(self, line):
        say(f"ok       {line}")

    def bad(self, line):
        self.failed = True
        say(f"MISSING  {line}")

    def unsure(self, line):
        say(f"not sure {line}")

    @contextlib.contextmanager
    def looking(self, what):
        try:
            yield
        except Stop as stop:
            self.bad(f"{what}: {stop}")


def check_tools(found):
    for tool, least, command in (("packer", (1, 10), ["packer", "version"]), ("terraform", (1, 9), ["terraform", "version"])):
        code, said = output(*command)
        version = re.search(r"v(\d+)\.(\d+)[\w.-]*", said)
        if code or not version:
            found.bad(f"{tool}: {said.strip().splitlines()[0] if said.strip() else 'no answer'}")
        elif (int(version[1]), int(version[2])) < least:
            found.bad(f"{tool} {version[0]} is too old: {least[0]}.{least[1]} or newer")
        else:
            found.ok(f"{tool} {version[0]}")
    for tool in ("ssh", "ssh-keygen", "curl", "tar"):
        if not shutil.which(tool):
            found.bad(f"{tool} isn't installed")
    if not any(map(shutil.which, ("xorriso", "mkisofs", "hdiutil"))):
        found.bad("nothing here makes a CD image: brew install xorriso")
    elif not any(map(shutil.which, ("xorriso", "mkisofs"))):
        found.unsure("whether Ubuntu's installer finds its answers on a CD that hdiutil makes, a mix of two formats that may hide its label: brew install xorriso")
    if shutil.which("ansible-playbook"):
        found.ok("ansible-playbook")
    else:
        found.unsure("ansible-playbook isn't installed: check will skip the hardening role, which leaves UBI-HARDEN without its list")
    if not re.fullmatch(r"[\w./-]+", str(KIT)):
        found.bad("the path to this folder has a space or a special character, which Packer may misread: use a clone elsewhere")
    if shutil.disk_usage(KIT).free < NEED_HERE_GB * 2**30:
        found.bad(f"this disk has less than {NEED_HERE_GB} GB free")


def find_iso(found, run):
    """The newest point release's version and checksum, from Ubuntu's signed list."""
    with tempfile.TemporaryDirectory(prefix="ubi", dir="/tmp") as folder:  # gpg's socket needs a short path
        for name in ("SHA256SUMS", "SHA256SUMS.gpg"):
            code, said = output("curl", "-fsSL", "--retry", "3", "-o", f"{folder}/{name}", f"{RELEASES}/{name}")
            if code:
                return found.bad(f"{RELEASES}/{name} can't be read: {said.strip()[-200:]}")
        listed = re.findall(r"^([0-9a-f]{64}) [ *]ubuntu-(26\.04(?:\.\d+)?)-live-server-amd64\.iso$", Path(folder, "SHA256SUMS").read_text(errors="replace"), re.M)
        if not listed:
            return found.bad("Ubuntu's SHA256SUMS lists no 26.04 server ISO")
        sha256, version = max(listed, key=lambda each: [int(part) for part in each[1].split(".")])
        signature = "not checked"
        if shutil.which("gpg"):
            gpg = ["gpg", "--homedir", folder, "--batch", "--status-fd", "1"]
            code, _ = output(*gpg, "--import", KEYRING)
            if code == 0:
                _, said = output(*gpg, "--verify", f"{folder}/SHA256SUMS.gpg", f"{folder}/SHA256SUMS")
                if not re.search(rf"^\[GNUPG:\] VALIDSIG {SIGNING_KEY} ", said, re.M):
                    return found.bad("Ubuntu's SHA256SUMS isn't signed by Ubuntu's key: don't go on")
                signature = f"signed by {SIGNING_KEY}"
            output("gpgconf", "--homedir", folder, "--kill", "all")
    if run["sha256"] and run["sha256"] != sha256 and (OUT / run["iso"]).exists():
        return found.bad("Ubuntu published a newer ISO since this run started: ./spike.py clean, then start again")
    run.save(version=version, sha256=sha256, signature=signature)
    found.ok(f"Ubuntu {version}, its checksum {signature}")
    if signature == "not checked":
        found.unsure("the checksum's signature: gpg isn't installed (brew install gnupg) or can't read the key, so it is trusted for coming from releases.ubuntu.com over HTTPS")


REACH = """hostname -I
for host in archive.ubuntu.com security.ubuntu.com; do
  address=$(getent ahostsv4 $host | awk 'NR == 1 { print $1 }')
  for port in 80 443; do
    if [ -n "$address" ] && timeout 8 bash -c "exec 3<> /dev/tcp/$address/$port" 2> /dev/null; then echo "ok $host:$port"; else echo "FAIL $host:$port"; fi
  done
done"""


def check_reach(found, network, beside):
    """What VMs on the build's network reach, tried from one that is there already. It only opens and closes connections.
    Signing in there also proves that this machine reaches the network over SSH, which build and check need."""
    code, said = output("ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", beside, REACH, timeout=90)
    addresses, _, tried = said.partition("\n")
    if code or "ubuntu.com" not in tried:
        if network == NETWORK:
            why = said.strip().splitlines()[-1][:200] if said.strip() else "no answer"
            return found.bad(f"SSH to {beside}, on {network}, where the build's VMs will be: {why}. Is the VPN on, and is your key loaded? Another VM there: --from user@host")
        return found.unsure(f"whether {network} reaches Ubuntu's servers: couldn't look from {beside}. Name another VM there with --from user@host")
    if network != NETWORK or not any(address.startswith(NETWORK_ADDRESSES) for address in addresses.split()):
        return found.unsure(f"whether {network} reaches Ubuntu's servers: {beside} isn't known to be on it. Name a VM that is with --from user@host")
    # Port 80 is what apt uses here; 443 is only noted.
    for host in ("archive.ubuntu.com", "security.ubuntu.com"):
        if f"ok {host}:80" in tried:
            found.ok(f"{network} reaches {host}:80" + ("" if f"ok {host}:443" in tried else ", but not port 443, which nothing here needs"))
        else:
            found.bad(f"{network} doesn't reach {host}:80: OPNsense must allow it")


def preflight(run, settings, options):
    run.start(options.network)
    found = Findings()
    check_tools(found)
    missing = settings.missing()
    if missing:
        found.bad(f"{', '.join(missing)}: put them in tf-config/terraform.tfvars, or in TF_VAR_<name>")
    else:
        with found.looking("the ESXi host"), Esxi(settings) as host:
            found.ok("signed in to the ESXi host" + (", its certificate unchecked" if settings.insecure else ""))
            run.save(host=" ".join(filter(None, [text(host.content, "version"), text(host.content, "build")])))
            free = host.free_gb()
            (found.ok if free >= NEED_DATASTORE_GB else found.bad)(f"{DATASTORE} has {free} GB free, and this needs {NEED_DATASTORE_GB}")
            (found.ok if host.find(f"ha-datacenter/network/{run['network']}") else found.bad)(f"the network {run['network']}")
            if not run["built"] and not run["trying"]:
                for name in (run["vm"], run["clone"]):
                    if host.vm(name):
                        found.bad(f"a VM is called {name} already")
    find_iso(found, run)
    check_reach(found, run["network"], options.beside)
    if not found.failed and run["sha256"]:
        make_key()
        for command in (["packer", "init", "."], ["packer", "validate", "-var", "build_password=preflight", "-var", "ssh_private_key_file=" + str(OUT / "key"), "."]):
            code, said = output(*command, cwd=KIT, timeout=300, env=packer_env(run, settings))
            if code:
                found.bad(f"{' '.join(command[:2])}: {hide(said, hidden_values(settings)).strip()[-800:]}")
                break
        else:
            found.ok("the template, with Packer's plugin")
    if found.failed:
        raise Stop("Not ready: see MISSING above. Nothing was made on the ESXi host.")
    say("Ready.")


def make_key():
    if not (OUT / "key").exists():
        code, said = output("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "ubi-spike", "-f", OUT / "key")
        if code:
            raise Stop(f"ssh-keygen: {said.strip()}")


# --- build ---

def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as opened:
        for part in iter(lambda: opened.read(1 << 20), b""):
            digest.update(part)
    return digest.hexdigest()


def get_iso(run):
    iso = OUT / run["iso"]
    if iso.exists() and sha256(iso) == run["sha256"]:
        return
    part = iso.with_suffix(".part")
    say(f"{now()}  Getting Ubuntu's ISO, 2.7 GB")
    code = subprocess.run(["curl", "-fL", "--retry", "3", "-C", "-", "--progress-bar", "-o", str(part), f"{RELEASES}/ubuntu-{run['version']}-live-server-amd64.iso"], env=clean_env()).returncode
    if code:
        raise Stop("The ISO's download stopped. Run ./spike.py build again: it goes on where it stopped.")
    if sha256(part) != run["sha256"]:
        part.unlink()
        raise Stop("The ISO isn't the one Ubuntu's checksum is for, so it was deleted. Run ./spike.py build again.")
    part.replace(iso)


# What a line of Packer's means, for whoever watches.
PROGRESS = [
    (r"Uploading \S+\.iso", "Copying the ISO to the ESXi host: the slowest part over a VPN"),
    (r"Creating virtual machine\.\.\.", "Making the VM"),
    (r"Typing boot command", "Starting the installer"),
    (r"Waiting for IP", "Installing Ubuntu, 10 to 25 minutes. Packer says little until it's done"),
    (r"Connected to SSH", "Ubuntu is installed and started. Reading what it has"),
    (r"Exporting to Open", "Copying the image to this Mac"),
]


def build(run, settings, options):
    if run["built"]:
        raise Stop("The image is built already. Next: ./spike.py clone")
    preflight(run, settings, options)
    get_iso(run)
    tried = []
    for number, guest_id in enumerate(GUEST_IDS, 1):
        with Esxi(settings) as host:
            # What a try before this one left: its VM, and an ISO cut short, which the next would take for a whole one.
            host.delete_vm(run["vm"])
            if not run["iso_uploaded"]:
                host.delete_file("packer_cache", run["iso"])
        shutil.rmtree(OUT / "image", ignore_errors=True)
        password = secrets.token_hex(16)
        run.save(trying=guest_id)
        seen = {"created": False, "booted": False, "errors": []}

        def each(line, seen=seen):
            for pattern, meaning in PROGRESS:
                if re.search(pattern, line):
                    say(f"{now()}  {meaning}")
            cd = re.search(r"Uploading (packer\w+\.iso) to", line)
            if cd:
                run.save(cds=[*run["cds"], cd[1]])
            if "Creating virtual machine..." in line:
                seen["created"] = True
                run.save(iso_uploaded=True)
            seen["booted"] = seen["booted"] or "for boot..." in line
            if re.search(r"error|fault|not supported|incorrect|not correct", line, re.I) and len(seen["errors"]) < 5:
                seen["errors"].append(line.split(": ", 1)[-1].strip()[:300])

        def look():
            screenshot(settings, run["vm"], "build")

        started = time.monotonic()
        say(f"{now()}  Building, with the guest ID {guest_id}")
        code = follow(["packer", "build", "."], OUT / f"build-{number}.log", packer_env(run, settings, guest_id=guest_id, build_password=password), hidden_values(settings, password), each, look)
        if code == 0:
            tried.append(f"{guest_id} works")
            run.save(guest_id=guest_id, guest_ids=tried, built=True, build_minutes=round((time.monotonic() - started) / 60))
            return say(f"{now()}  The image is built. Next: ./spike.py clone")
        if not seen["created"] or seen["booted"]:
            run.save(guest_ids=tried, build_error=seen["errors"])
            raise Stop("The build stopped: the reason is above. out/screens/build.png shows the VM's screen from its last minute, if the host gave one. ./spike.py collect writes down what there is.")
        tried.append(f"{guest_id} refused: {'; '.join(seen['errors'][:2]) or 'see the log'}")
        run.save(guest_ids=tried)
        say(f"{now()}  The host didn't take {guest_id}.")
    raise Stop("The host took none of the guest IDs. ./spike.py collect writes down what it said.")


# --- the clone ---

def clone(run, settings, options):
    run.need("built", "build")
    if run["address"]:
        raise Stop("The clone is there already. Next: ./spike.py check")
    env, hidden = terraform_env(run, settings), hidden_values(settings)
    code = follow(terraform("init", "-input=false", "-no-color", f"-backend-config=path={OUT / 'clone.tfstate'}"), OUT / "clone-init.log", env, hidden)
    if code:
        raise Stop("terraform init failed: the reason is above.")
    run.save(cloning=True)
    say(f"{now()}  Deploying the clone, about 5 to 15 minutes over a VPN")
    code = follow(terraform("apply", "-auto-approve", "-input=false", "-no-color"), OUT / "clone.log", env, hidden, every_minute=lambda: screenshot(settings, run["clone"], "clone"))
    if code:
        screenshot(settings, run["clone"], "clone")
        raise Stop("The clone didn't come up: the reason is above. No address means no network, which is an answer too. Next: ./spike.py collect, then clean.")
    code, address = output(*terraform("output", "-raw", "address"), env=env)
    if code or not re.fullmatch(r"[\d.]+", address.strip()):
        raise Stop("Terraform gave no address for the clone.")
    run.save(address=address.strip())
    wait_ssh(run)
    say(f"{now()}  The clone is up. Next: ./spike.py check")


def wait_ssh(run, minutes=10, boot=None):
    """Until the clone answers SSH, and has restarted since boot was read."""
    until = time.monotonic() + minutes * 60
    while time.monotonic() < until:
        code, said = ssh(run, "cat", "/proc/sys/kernel/random/boot_id", timeout=30)
        if code == 0 and said.strip() != boot:
            return said.strip()
        time.sleep(5)
    raise Stop("The clone doesn't answer SSH as engineer. Is the VPN on? If it is, that's an answer: ./spike.py collect, then clean.")


def harden(run):
    """The image's hardening role on the clone, and how much it changed there."""
    return output(
        "ansible-playbook", "-i", f"{run['address']},", "-u", "engineer", "--private-key", OUT / "key",
        "--ssh-common-args", f"-F none -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile={OUT / 'known_hosts'}", KIT / "harden-spike.yml",
        timeout=1800, env=clean_env(ANSIBLE_CONFIG=str(REPO / "images" / "ansible.cfg"), ANSIBLE_ROLES_PATH=str(REPO / "images" / "roles")))


def changes(said):
    """What Ansible's recap counts, and the tasks that changed something."""
    recap = re.search(r"changed=(\d+)", said)
    tasks = re.findall(r"^TASK \[([^\]]*)\][^\n]*\n(?:(?!^TASK )[^\n]*\n)*?changed: ", said, re.M)
    return f"{recap[1]} changed{': ' + '; '.join(tasks) if tasks else ''}" if recap else "it didn't reach its end"


def check(run, settings, options):
    run.need("address", "clone")
    lines = []

    def note(title, code_said):
        lines.append(f"### {title}\n{code_said[1].rstrip()}\n(exit {code_said[0]})\n")
        path = OUT / "clone.txt"
        path.write_text("\n".join(lines))
        path.chmod(0o600)
        return code_said

    boot = wait_ssh(run)
    say(f"{now()}  Looking at the clone")
    lines.append(ssh(run, "sudo", "sh", "-s", "clone", script=KIT / "guest.sh", timeout=600)[1])
    note("check-clone.sh", ssh(run, "sudo", "sh", "-s", str(CLONE_DISK_GB), script=REPO / "images" / "check-clone.sh"))
    say(f"{now()}  Restarting it once")
    ssh(run, "sudo", "systemctl", "reboot")
    try:
        wait_ssh(run, boot=boot)
        lines.append("fact clone-restart: it came back with the same address\n")
        note("after a restart", ssh(run, "ls /etc/netplan; systemctl --failed --no-pager --plain; timedatectl show -p NTPSynchronized"))
    except Stop:
        lines.append("fact clone-restart: it didn't come back within 10 minutes\n")
    if shutil.which("ansible-playbook"):
        # Last: the role's firewall and SSH settings may lock this out, and that is an answer.
        say(f"{now()}  Trying the hardening role: its failures are answers")
        code, said = note("hardening role", harden(run))
        failed = re.findall(r"^TASK \[([^\]]*)\][^\n]*\n(?:(?!^TASK )[^\n]*\n)*?(?:fatal|failed): ", said, re.M)
        lines.append(f"fact hardening: {len(failed)} tasks failed{': ' + '; '.join(failed) if failed else ''}, {changes(said)} (exit {code})\n")
        note("after the hardening role", ssh(run, "sudo -n true && echo sudo works; systemctl --failed --no-pager --plain"))
    else:
        lines.append("fact hardening: not tried, no ansible-playbook\n")
    note("", (0, ""))
    run.save(checked=True)
    say(f"{now()}  Done. Next: ./spike.py collect")


# --- the answers ---

def hidden_values(settings, *more):
    """What is replaced wherever it appears. The user only when it isn't a common word: 'root' is in half of all lines."""
    values = [settings.password, settings.server, *more]
    values += [settings.user] if settings.user not in ("root", "") and len(settings.user) > 3 else []
    return sorted({form for value in values if value for form in forms(value)}, key=len, reverse=True)


def forms(value):
    """A value as it is, and as XML, JSON (Python's and Go's) and URLs write it."""
    quoted = json.dumps(value)[1:-1]
    go = quoted.replace("&", "\\u0026").replace("<", "\\u003c").replace(">", "\\u003e")
    return {value, escape(value), escape(value, {'"': "&quot;", "'": "&#39;"}), quoted, json.dumps(value, ensure_ascii=False)[1:-1], go, quote(value), quote(value, safe=""), quote_plus(value)}


PRIVATE = [
    (r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\Z)", "<key>"),
    (r"\b(?:ssh-(?:ed25519|rsa)|ecdsa-sha2-\S+) [A-Za-z0-9+/=]+", "<key>"),
    (r"\$(?:2[aby]|5|6|y|gy)\$[^\s\"':]+", "<hash>"),
    (r"\bSHA256:[A-Za-z0-9+/]{43}", "<fingerprint>"),
    (r"\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b", "<mac>"),
    (r"\b[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\b", "<id>"),
    (r"\b[0-9a-f]{32}\b", "<id>"),
    (r"(?<!\d)(?<!ubuntu)(?:\d{1,3}\.){3}\d{1,3}", "<address>"),  # also inside a longer name, but not 1ubuntu0.26.04.1
    (r"(?<![\w:])(?:[0-9a-fA-F]{1,4}:){3,7}[0-9a-fA-F]{1,4}(?![\w:])", "<address>"),
    (r"(?<![\w:])[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4})*::(?:[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4})*)?(?![\w:])", "<address>"),
]


def scrub(content, settings):
    content = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]|[^\t\n\x20-\x7e\u00a0-\uffff]", "", hide(content, hidden_values(settings)))
    content = content.replace(str(REPO), "<repo>").replace(str(Path.home()), "~")
    if len(getpass.getuser()) > 3 and getpass.getuser() != "root":
        content = re.sub(rf"\b{re.escape(getpass.getuser())}\b", "<me>", content)
    for pattern, instead in PRIVATE:
        content = re.sub(pattern, instead, content, flags=re.S)
    return content.replace("```", "'''")


QUESTIONS = [
    ("OQ-12: where minisign, age and jq come from", ["component-minisign", "component-age", "component-jq", "apt-components", "apt-suites", "apt-update"]),
    ("Boot line and installer", ["os", "boot-line-semicolon", "live-ssh", "live-vmware-tools", "password-hash"]),
    ("Kernel", ["kernel-packages", "kernel-running", "kernel-hwe", "kernel-after-base", "clone-kernel"]),
    ("Disk", ["root-partition", "active-swap", "build-swap-img", "disk-used-after-base", "clone-root", "clone-swap"]),
    ("Installer's leftovers, on the build VM, in the image and on the clone", [f"{where}-{what}" for what in ("cloud-files", "netplan-files", "netplan-has-mac", "hostname", "machine-id", "host-key") for where in ("build", "image", "clone")]),
    ("base.sh and generalize.sh, unchanged", ["base.sh", "generalize.sh", "network-after-generalize", "sudo", "visudo", "coreutils"]),
    ("Ubuntu Pro and the login message", ["pro-package", "pro-attached", "pro-status-file", "pro-apt-news", "motd-news"]),
    ("needrestart", ["needrestart"]),
    ("Time (OQ-13)", ["time-service", "chrony", "time-servers", "nts-port-4460", "chrony-synced", "clone-time"]),
    ("Snaps", ["snaps"]),
    ("For UBI-HARDEN, before anything is changed", ["purge-installed", "purge-removes", "purge-takes-needed", "needrestart-mode", "apparmor", "login-umask", "pwquality", "build-cloud-init"]),
    ("What base.sh and generalize.sh changed", ["base-removed", "generalize-removed", "time-after-base", "rpctool"]),
    ("The clone", ["clone-interface", "clone-datasource", "clone-boot", "clone-cloud-init", "clone-build-user", "clone-ssh-passwords", "clone-restart"]),
    ("Hardening role", ["hardening"]),
]


def leaks(content, settings):
    found = [value for value in hidden_values(settings) if value in content]
    return bool(found) or any(re.search(pattern, content, re.S) for pattern, _ in PRIVATE)


def collect(run, settings, options):
    if not run["id"]:
        raise Stop("There is nothing to collect: run ./spike.py build first.")
    raw = "\n".join((OUT / name).read_text(errors="replace") for name in ("findings.txt", "scripts.txt", "clone.txt") if (OUT / name).is_file())
    facts = dict(re.findall(r"^fact ([\w.-]+): (.*)$", raw, re.M))
    commit = output("git", "-C", REPO, "rev-parse", "--short", "HEAD")[1].strip()
    guest_ids = run["guest_ids"] or []
    lines = [
        f"Ubuntu 26.04 spike (UBI-SPIKE), {run['started']}, op-works {commit}",
        f"Ubuntu {run['version']}, ISO SHA-256 {run['sha256']}, {run['signature']}",
        f"ESXi {run['host']}, network {run['network']}, build {run['build_minutes'] or '?'} minutes",
        f"Got as far as: {'check' if run['checked'] else 'clone' if run['address'] else 'build' if run['built'] else 'before the image was built'}",
        "", "OQ-11: the guest ID", *(f"  {each}" for each in guest_ids or ["no answer yet"]),
    ]
    if not run["built"]:
        lines += [f"  the build stopped: {each}" for each in run["build_error"] or []]
    for title, names in QUESTIONS:
        lines += ["", title, *(f"  {name}: {facts.get(name, 'no answer')}" for name in names)]
    for name in ("machine-id", "host-key"):
        build_mark, clone_mark = facts.get(f"build-{name}"), facts.get(f"clone-{name}")
        if build_mark and clone_mark:
            lines.append(f"  the clone's {name} is {'the SAME as the build VM’s' if build_mark == clone_mark else 'its own'}")
    lines += ["", "Raw output, long parts cut (whole in out/ on the Mac)"]
    for section in re.split(r"^(?=### )", raw, flags=re.M)[1:]:
        shown = [line[:300] for line in section.rstrip().splitlines() if not line.startswith("fact ")]
        lines += ["", *shown[:SECTION_LINES], *([f"... {len(shown) - SECTION_LINES} more lines"] if len(shown) > SECTION_LINES else [])]
    content = scrub("\n".join(lines), settings)
    if len(content) > ANSWERS_LIMIT:
        content = content[:ANSWERS_LIMIT] + "\n... cut here"
    if leaks(content, settings):
        raise Stop("Something private would be left in the answers, so none were written. Say so in the session: don't paste the files in out/.")
    path = OUT / "answers.txt"
    path.write_text(f"```text\n{content}\n```\n")  # as code, so GitHub makes no mentions or links of it
    path.chmod(0o600)
    say(f"Written: {path}\nRead it through once, then paste it all in the issue. To copy it: pbcopy < '{path}'")


# --- clean ---

def clean(run, settings, options):
    if not run["id"]:
        return say("Nothing to clean.")
    if settings.missing():
        raise Stop(f"{', '.join(settings.missing())}: clean needs the ESXi host's credentials.")
    if run["cloning"] and (OUT / "clone.tfstate").exists():
        code = follow(terraform("destroy", "-auto-approve", "-input=false", "-no-color"), OUT / "destroy.log", terraform_env(run, settings), hidden_values(settings))
        say("Terraform removed the clone." if code == 0 else "Terraform couldn't remove the clone: removing it by its name.")
    with Esxi(settings) as host:
        for name in (run["clone"], run["vm"]):
            if host.delete_vm(name):
                say(f"Removed the VM {name}.")
        for name in (run["iso"], *run["cds"]):
            if host.delete_file("packer_cache", name):
                say(f"Removed {name} from the datastore.")
        left = [name for name in (run["clone"], run["vm"]) if host.vm(name)]
    if left:
        raise Stop(f"Still there: {', '.join(left)}. Run clean again.")
    for path in OUT.iterdir():
        if path.name not in ("answers.txt", "lock"):
            shutil.rmtree(path) if path.is_dir() else path.unlink()
    LOCK.unlink(missing_ok=True)
    say("Everything the spike made is gone. Its answers, if collected, are still in out/answers.txt.")


STEPS = {"preflight": preflight, "build": build, "clone": clone, "check": check, "collect": collect, "clean": clean}


@contextlib.contextmanager
def alone():
    """One step at a time, with the Mac kept awake."""
    OUT.mkdir(mode=0o700, exist_ok=True)
    with open(OUT / "lock", "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise Stop("Another step is running.") from None
        awake = subprocess.Popen(["caffeinate", "-ims", "-w", str(os.getpid())]) if shutil.which("caffeinate") else None
        try:
            yield
        finally:
            if awake:
                awake.terminate()
                awake.wait()


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("step", choices=STEPS)
    parser.add_argument("--insecure", action="store_true", help="don't check the ESXi host's certificate, as vsphere_allow_unverified_ssl = true")
    parser.add_argument("--network", help=f"the port group to build on, {NETWORK} by default")
    parser.add_argument("--from", dest="beside", default="engineer@lb.hostilecity.net", help="a VM on that network, to see what it reaches")
    options = parser.parse_args(arguments)
    os.umask(0o077)
    try:
        with alone():
            STEPS[options.step](Run(), Settings(options.insecure), options)
    except Stop as stop:
        say(str(stop))
        return 1
    except KeyboardInterrupt:
        say("Stopped. ./spike.py clean removes what is left.")
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
