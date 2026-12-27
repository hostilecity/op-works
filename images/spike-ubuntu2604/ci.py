#!/usr/bin/env python3
"""UBI-SPIKE (#163) without the ESXi host: the same install, clone and questions as spike.py, in QEMU on a GitHub-hosted
runner (.github/workflows/ubuntu-spike.yml). Only there: it changes the machine's network, as root.

  ./ci.py http      installs as the image's own template does (images/ubuntu2604): its boot command, and its autoinstall over HTTP
  ./ci.py cidata    installs as the spike's template does, with the autoinstall on a CD

Both then run the image's own scripts and answer the questions. Over HTTP it also fails when the image is wrong (WANTED).

The VM has what the build VM has: BIOS, pvscsi, and vmxnet3 in PCI slot 192. It says that it is VMware's, and a stand-in
for vmware-rpctool gives the clone its guestinfo, so cloud-init's VMware datasource runs for real and only the way to the
host is missing. A failed answer is an answer: but for WANTED, this fails only when a question got none."""
import base64
import contextlib
import http.server
import json
import os
import re
import secrets
import socket
import string
import subprocess
import sys
import threading
import time
from pathlib import Path

import spike
from spike import KIT, OUT, REPO, Stop, now, output, say, ssh

IMAGE = REPO / "images/ubuntu2604"  # the image's own template (UBI-TEMPLATE)
SCRIPTS = REPO / "images/scripts"
GATEWAY = "192.0.2.1"  # a documentation network: it is on the runner only
BRIDGE, TAP = "spike0", "spiketap0"
LEASES = OUT / "leases"
MACS = {"build": "00:50:56:00:00:01", "clone": "00:50:56:00:00:02"}
BUILD_DISK_GB = 15  # as both templates'
INSTALL_WAIT = 30 * 60
QUESTION = ("Only asked in CI", ["installed-from", "autoinstall-asked", "packer-first-sign-in", "first-boot-wait", "wait-without-result", "live-ssh-port", "live-address", "shutdown-command", "clone-test-boot", "clone-baseline", "broken-baseline", "clone-user-data", "check-clone", "build-hardening", "hardened-restart", "hardened-updates", "hardened-firewall", "hardened-sources", "hardened-prompt", "hardened-unwanted", "hardened-snaps",
                                  "hardened-needrestart", "hardened-news", "hardened-umask", "hardened-pwquality", "hardened-kept", "hardened-time", "hardened-again",
                                  "sources-preserved", "sources-no-file", "pro-attach-assume-yes", "pro-attach-options", "pro-detach-assume-yes"])

# What the image must have, in the run that installs as its template does: { answer: what it must match }.
WANTED = {
    "first-boot-wait": r".*after it the last stage was (active|inactive) and had written its result", "base.sh": "ran to its end", "generalize.sh": "ran to its end", "network-after-generalize": "set up by",
    "wait-without-result": "the script waits for it", "time-after-base": r"chrony active, systemd-timesyncd (inactive|none)?$", "image-hostname": "localhost$", "image-netplan-files": r"01-homelab\.yaml$", "image-netplan-has-mac": "no$", "build-swap-img": "no$",
    "image-cloud-files": r"(?!.*(99-installer|subiquity|curtin)).*\b90-apt-sources\.cfg\b", "kernel-hwe": "no$", "active-swap": "none$", "shutdown-command": "the build user's password", "clone-interface": "en",
    "clone-datasource": "vmware$", "clone-boot": "cloud-init ended well", "clone-build-user": "removed", "clone-test-boot": r'\{"started":"ok","cloud_init":"ok","disk":"ok",', "clone-user-data": ".*wrote over it",
    # The baseline gate (UBI-GATES), as the test boot reports it, and once somebody has put back what it is there to find.
    "clone-baseline": "ok$", "broken-baseline": r"snapd installed; .*source resolute-backports from archive\.ubuntu\.com", "check-clone": "passes",
    "clone-time": ".*chrony active", "sources-preserved": "as the image had them",
    # Hardened as it is built (UBI-HARDEN): on its clone the role finds nothing to change, at first and after a restart.
    "build-hardening": "ran to its end", "purge-takes-needed": "none$", "hardening": r"0 tasks failed, 0 changed \(exit 0\)", "hardened-again": r"0 changed \(exit 0\)", "hardened-restart": "it came back",
    "hardened-sources": "main resolute resolute-security resolute-updates restricted universe$", "hardened-prompt": "never$", "hardened-unwanted": "none$", "hardened-snaps": "none$",
    "hardened-needrestart": "set to: 'l';", "hardened-news": "apt_news False, motd-news 0$", "hardened-umask": "027, in this session 0027$", "hardened-pwquality": "libpam-pwquality .*minlen = 14, minclass = 4, .* 1 line",
    "hardened-kept": "apparmor chrony cloud-guest-utils cloud-init linux-generic minisign needrestart netplan.io nftables open-vm-tools openssh-server sudo ubuntu-pro-client unattended-upgrades$",
    "hardened-time": "chrony active", "hardened-firewall": ".*policy drop;.*ufw inactive$",
}

# The services that Ubuntu instances can have (UBI-ROLES), installed on the clone by the console's own playbook.
SERVICES = ("Services on the clone, only asked in CI", ["services-check-first", "services-install", "services-again", "services-docker", "services-postgres", "services-backup", "services-after-restart"])
WANTED |= {
    "services-install": r"\d+ changed.* \(exit 0\)", "services-again": r"0 changed \(exit 0\)", "services-docker": r"resolute https://download\.docker\.com/linux/ubuntu ?, active, waits for the network: enabled$",
    "services-postgres": r"PostgreSQL 17\.\d+ .*shop_production", "services-backup": r"timer active, age v?\d.*, jq-\d", "services-after-restart": r"PostgreSQL 17\.\d+ .*, failed units: none$",
}

KEYS = {" ": "spc", "-": "minus", "/": "slash", ".": "dot", "=": "equal", "'": "apostrophe", ";": "semicolon", ":": "shift semicolon", "_": "shift minus"}
KEYS |= {each: each for each in string.ascii_lowercase + string.digits}

# In the clone, in place of open-vm-tools' own: guestinfo from files, which "info-set" changes, as the host would.
RPCTOOL = """#!/bin/sh
# UBI-SPIKE's stand-in (images/spike-ubuntu2604/ci.py).
set -f
set -- $*
at=/var/lib/spike-guestinfo/$2
case $1 in
  info-get) [ -f "$at" ] && cat "$at" || { printf 'No value found' >&2; exit 1; } ;;
  info-set) shift 2; printf '%s' "$*" > "$at" ;;
esac
"""


def sudo(*command):
    code, said = output("sudo", *command)
    if code:
        raise Stop(f"{' '.join(map(str, command))}: {said.strip()[-500:]}")
    return said


def boot_command(url=None):
    """The template's own, as (keys, seconds to wait) steps: the image's with a URL to fetch the autoinstall from, else the spike's."""
    template = (IMAGE / "ubuntu2604.pkr.hcl" if url else KIT / "ubuntu2604-spike.pkr.hcl").read_text()
    lines = re.findall(r'"((?:[^"\\]|\\.)*)"', re.search(r"boot_command = \[(.*?)\n  \]", template, re.S)[1])
    typed = "".join(json.loads(f'"{line}"') for line in lines)
    typed = typed.replace("${local.answers}", url or "")
    steps = [(int(re.search(r'boot_wait = "(\d+)s"', template)[1]), [])]
    for special, plain in re.findall(r"<(\w+)>|(.)", typed):
        if special.startswith("wait"):
            steps.append((int(special[4:] or 1), []))
        else:
            steps[-1][1].append("ret" if special == "enter" else KEYS[plain])
    return steps


class Vm:
    def __init__(self, name, disk, cds=()):
        self.path = OUT / f"{name}.qmp"
        self.path.unlink(missing_ok=True)
        command = [
            "qemu-system-x86_64", "-name", name, "-machine", "q35,accel=kvm,vmport=on", "-cpu", "host,kvm=off", "-smp", "2", "-m", "4096", "-display", "none", "-vga", "std",
            "-smbios", "type=1,manufacturer=VMware,, Inc.,product=VMware Virtual Platform", "-qmp", f"unix:{self.path},server=on,wait=off",
            # Slot numbers as the host gives them, not ACPI's, so that the network card gets the name that it gets there.
            "-global", "ICH9-LPC.acpi-pci-hotplug-with-bridge-support=off", "-device", "pcie-root-port,id=slot192,chassis=1,slot=192",
            "-netdev", f"tap,id=net,ifname={TAP},script=no,downscript=no", "-device", f"vmxnet3,netdev=net,bus=slot192,mac={MACS[name]},romfile=",
            "-device", "pvscsi,id=scsi", "-drive", f"if=none,id=disk,format=raw,cache=unsafe,discard=unmap,file={disk}", "-device", "scsi-hd,bus=scsi.0,drive=disk,bootindex=1",
        ]
        for number, cd in enumerate(cds):
            command += ["-drive", f"if=none,id=cd{number},media=cdrom,readonly=on,format=raw,file={cd}", "-device", f"ide-cd,bus=ide.{number},drive=cd{number},bootindex={number + 2}"]
        self.log = open(OUT / f"{name}-qemu.log", "w")
        self.process = subprocess.Popen(command, stdout=self.log, stderr=subprocess.STDOUT)
        self.qmp = None
        for _ in range(50):
            with contextlib.suppress(OSError):
                connection = socket.socket(socket.AF_UNIX)
                connection.settimeout(30)
                connection.connect(str(self.path))
                self.qmp = connection.makefile("rw")
                break
            time.sleep(0.2)
        if not self.qmp:
            raise Stop(f"QEMU didn't start: {(OUT / f'{name}-qemu.log').read_text()[-500:]}")
        self.qmp.readline()
        self.ask("qmp_capabilities")

    def ask(self, command, **arguments):
        self.qmp.write(json.dumps({"execute": command, "arguments": arguments}) + "\n")
        self.qmp.flush()
        while True:
            answer = json.loads(self.qmp.readline())
            if "error" in answer:
                raise Stop(f"QEMU refused {command}: {answer['error'].get('desc')}")
            if "return" in answer:
                return answer["return"]

    def type(self, steps):
        for wait, keys in steps:
            time.sleep(wait)
            for key in keys:
                self.ask("send-key", keys=[{"type": "qcode", "data": part} for part in key.split()], **{"hold-time": 20})
                time.sleep(0.06)

    def screen(self, name):
        with contextlib.suppress(Exception):
            path = OUT / f"{name}.png"
            self.ask("screendump", filename=str(path), format="png")
            return path

    def running(self):
        return self.process.poll() is None

    def off(self, minutes):
        """Whether it powered itself off in time. It is off afterwards either way."""
        try:
            self.process.wait(minutes * 60)
            return True
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
            return False


class Answers:
    """The autoinstall over HTTP, in a folder with a random name, as the preseed server gives it."""
    def __init__(self, folder):
        self.asked = asked = []
        name = secrets.token_hex(16)

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                file = folder / self.path.removeprefix(f"/{name}/")
                found = file.name in ("user-data", "meta-data") and file.is_file()
                asked.append(f"{file.name} {200 if found else 404}")
                content = file.read_bytes() if found else b""
                self.send_response(200 if found else 404)
                self.send_header("Content-Length", str(len(content)))
                self.end_headers()
                self.wfile.write(content)

            def log_message(self, *_):
                pass

        self.server = http.server.ThreadingHTTPServer((GATEWAY, 0), Handler)
        self.url = f"http://{GATEWAY}:{self.server.server_port}/{name}/"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()


def network():
    """A bridge with DHCP, DNS and a way out, so that a VM has an address of its own that SSH reaches at port 22."""
    if os.environ.get("GITHUB_ACTIONS") != "true":
        raise Stop("Only on a GitHub runner, thrown away after: it changes the machine's network.")
    sudo("chmod", "0666", "/dev/kvm")
    sudo("ip", "link", "add", BRIDGE, "type", "bridge")
    sudo("ip", "address", "add", f"{GATEWAY}/24", "dev", BRIDGE)
    sudo("ip", "tuntap", "add", "dev", TAP, "mode", "tap", "user", str(os.getuid()))
    sudo("ip", "link", "set", TAP, "master", BRIDGE, "up")
    sudo("ip", "link", "set", BRIDGE, "up")
    sudo("sysctl", "-qw", "net.ipv4.ip_forward=1")
    for rule in (["-I", "FORWARD", "-i", BRIDGE, "-j", "ACCEPT"], ["-I", "FORWARD", "-o", BRIDGE, "-j", "ACCEPT"], ["-t", "nat", "-A", "POSTROUTING", "-s", f"{GATEWAY}/24", "!", "-o", BRIDGE, "-j", "MASQUERADE"]):
        sudo("iptables", *rule)
    LEASES.touch()
    LEASES.chmod(0o666)
    sudo("dnsmasq", f"--interface={BRIDGE}", "--bind-interfaces", "--except-interface=lo", "--dhcp-range=192.0.2.10,192.0.2.99", f"--dhcp-leasefile={LEASES}", "--dhcp-authoritative", "--user=root", "--conf-file=/dev/null")


def addresses(name):
    """Every address that the VM was given, the newest first, with the client ID it asked with."""
    found = [line.split() for line in LEASES.read_text().splitlines()]
    return [(each[2], each[4]) for each in sorted(found, reverse=True) if len(each) > 4 and each[1] == MACS[name]]


def client_kind(client):
    return {"01": "made from the network card's MAC address", "ff": "a DUID", "*": "or rather none"}.get(client.split(":")[0], "of another kind")


def port_open(address):
    with contextlib.suppress(OSError), socket.create_connection((address, 22), timeout=2) as connection:
        return connection.recv(4) == b"SSH-"
    return False


def user_data(password, way):
    import crypt  # gone in Python 3.13; the runner has 3.12

    form = "bcrypt" if way == "cidata" else "sha512"  # as Packer makes it, and as the console's worker does
    salt = secrets.token_hex(11)
    hashed = crypt.crypt(password, f"$2a$10${salt}" if form == "bcrypt" else f"$6${salt[:16]}$")
    if not hashed or len(hashed) < 40:
        raise Stop(f"This machine can't make a {form} hash.")
    values = {"build_password_hash": hashed, "ssh_public_key": (OUT / "key.pub").read_text().strip()}
    folder = OUT / "answers"
    folder.mkdir(exist_ok=True)
    template = (KIT / "cd/user-data.pkrtpl" if way == "cidata" else IMAGE / "http/user-data.pkrtpl").read_text()
    if way == "http":  # the image's own, and this machine's key: Packer signs in with the password, which guest.sh tries too
        template = template.replace("  ssh:\n", '  ssh:\n    authorized-keys: ["${ssh_public_key}"]\n', 1)
    (folder / "user-data").write_text(re.sub(r"\$\{(\w+)\}", lambda found: values[found[1]], template))
    (folder / "meta-data").write_text("")
    return folder


def packer(run, *command, **options):
    """As the build user, over the one connection that connect() keeps, or a new one before that."""
    (OUT / "known_hosts").unlink(missing_ok=True)  # Packer doesn't look at them either
    return ssh(run, *command, user="packer", options=("-o", f"ControlPath={OUT}/ssh"), **options)


def connect(run):
    """Packer has one connection for everything, so what base.sh and generalize.sh do to SSH doesn't end it."""
    subprocess.Popen(["ssh", "-F", "none", "-N", "-M", "-i", OUT / "key", "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
                      "-o", f"ControlPath={OUT}/ssh", f"packer@{run['address']}"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(30):
        if (OUT / "ssh").exists():
            return
        time.sleep(1)
    raise Stop("SSH's connection to the VM didn't stay.")


def as_packer(run, path):
    """Runs a script in the VM as the image's template does (its execute_command)."""
    code, said = packer(run, f"umask 077; cat > /tmp/{path.name}", script=path)
    return (code, said) if code else packer(run, f"sudo -S sh -eux /tmp/{path.name}", script=OUT / "password", timeout=900)


def first_boot(run, facts):
    """What cloud-init says at the first sign-in, and whether the image's own wait outlasts it."""
    look = "echo \"$(sudo -n cloud-init status 2> /dev/null | head -n 1), last stage $(systemctl show -p ActiveState --value cloud-final.service), $(test -s /run/cloud-init/result.json && echo result || echo 'no result'), $(test -e /etc/cloud/cloud-init.disabled && echo 'disabled by a file' || echo 'no file disables it')\""
    before, started = packer(run, look)[1].strip(), time.monotonic()
    facts["build-cloud-init"] = f"{before}, when Packer can first sign in"
    code, said = as_packer(run, SCRIPTS / "wait-first-boot.sh")
    if code:
        raise Stop(f"wait-first-boot.sh stopped: {said.strip()[-500:]}")
    after = packer(run, look)[1].strip()
    state = re.search(r"last stage (\w+), result", after)
    facts["first-boot-wait"] = f"{round(time.monotonic() - started)} s; before it: {before}; " + (f"after it the last stage was {state[1]} and had written its result" if state else f"after it: {after}")
    # The first boot has mostly ended by the first sign-in. So once more without its result, which comes back after ten seconds.
    said = packer(run, """at=/run/cloud-init/result.json; sudo -n mv $at $at.kept
        from=$(date +%s); sudo -n cloud-init status --wait > /dev/null 2>&1; alone=$(($(date +%s) - from))
        (sleep 10; sudo -n mv $at.kept $at) > /dev/null 2>&1 &
        from=$(date +%s); sudo -n sh /tmp/wait-first-boot.sh > /dev/null 2>&1; echo "$? $alone $(($(date +%s) - from))" """, timeout=120)[1].split()
    code, alone, script = map(int, said) if len(said) == 3 else (1, -1, -1)
    facts["wait-without-result"] = f"{'the script waits for it' if code == 0 and script >= 8 else 'THE SCRIPT DOES NOT WAIT'}: {script} s, and cloud-init status --wait alone {alone} s"


def harden_image(run, facts):
    """The hardening role on the build VM, where the image's template runs it: as the build user, after base.sh and before generalize.sh."""
    code, said = output(
        "ansible-playbook", "-i", f"{run['address']},", "-u", "packer", "--private-key", OUT / "key", "--extra-vars", "harden_admin_user=engineer",
        "--ssh-common-args", "-F none -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null", REPO / "images" / "harden.yml",
        timeout=1800, env=spike.clean_env(ANSIBLE_CONFIG=str(REPO / "images" / "ansible.cfg")))
    if code:
        raise Stop(f"The hardening role stopped on the build VM: {said.strip()[-1500:]}")
    facts["build-hardening"] = f"ran to its end: {spike.changes(said).split(':')[0]}"
    say(f"{now()}  hardening role: done")


def install(run, vm, facts):
    """Until the build user can sign in, tried all along as Packer does."""
    started, looks, answered, seen = time.monotonic(), 0, 0, set()
    while time.monotonic() - started < INSTALL_WAIT:
        if not vm.running():
            raise Stop("The VM stopped during the install.")
        for address, client in addresses("build"):
            looks += 1
            seen.add(client)
            if not port_open(address):
                continue
            run.save(address=address)
            if packer(run, "true", timeout=30)[0] == 0:
                connect(run)
                minutes = round((time.monotonic() - started) / 60, 1)
                root = packer(run, "findmnt -n -o SOURCE,FSTYPE /")[1].strip()
                facts["packer-first-sign-in"] = f"after {minutes} minutes, to a system on {root}"
                facts["live-address"] = f"the live session and the installed system asked DHCP with {'the same client ID, ' + client_kind(client) if len(seen) == 1 else 'different client IDs, so a server that goes by them gives each its own address'}"
                facts["live-ssh-port"] = f"answered {answered} of {looks - 1} looks before that, and never let the build user in"
                return minutes
            answered += 1
        vm.screen("last")
        time.sleep(5)
    raise Stop(f"Nobody could sign in within {INSTALL_WAIT // 60} minutes.")


def build(run, way, password, facts):
    folder = user_data(password, way)
    disk, cds, answers = OUT / "disk.raw", [OUT / run["iso"]], None
    with open(disk, "wb") as made:
        made.truncate(BUILD_DISK_GB * 2**30)
    if way == "cidata":
        code, said = output("xorriso", "-as", "mkisofs", "-quiet", "-J", "-r", "-V", "cidata", "-o", OUT / "cidata.iso", folder)
        if code:
            raise Stop(f"xorriso: {said[-500:]}")
        cds.append(OUT / "cidata.iso")
    else:
        answers = Answers(folder)
    vm = Vm("build", disk, cds)
    try:
        say(f"{now()}  Typing the boot command")
        vm.type(boot_command(answers and answers.url))
        vm.screen("typed")
        say(f"{now()}  Installing Ubuntu")
        run.save(build_minutes=install(run, vm, facts))
        facts["installed-from"] = "a CD labelled cidata" if way == "cidata" else "HTTP, with 'ds=nocloud;s=http://<address>:<port>/<folder>/' on the boot line, in single quotes"
        facts["autoinstall-asked"] = "not over HTTP" if way == "cidata" else ", ".join(answers.asked)
        if way == "http":  # the spike's autoinstall writes these down; the image's has no such lines
            facts["boot-line-semicolon"] = "kept: the installer fetched its answers from the address after it"
            facts["live-ssh"] = facts["live-vmware-tools"] = "not asked: the image's template has both masked"
        else:
            facts["build-hardening"] = "not here: the role is tried on the clone"
        first_boot(run, facts)
        say(f"{now()}  Installed. Reading what it has, then running base.sh and generalize.sh")
        for path in (KIT / "guest.sh", SCRIPTS / "base.sh", SCRIPTS / "generalize.sh", REPO / "images/files/99-homelab.cfg", OUT / "password"):
            code, said = packer(run, f"umask 077; cat > /tmp/{path.name}", script=path)
            if code:
                raise Stop(f"Copying {path.name} to the VM: {said.strip()}")
        packer(run, "chmod 0644 /tmp/99-homelab.cfg; mv /tmp/password /tmp/build-password; sudo -n install -d -m 0755 /run/spike; "
                    "sudo -n install -m 0600 /tmp/guest.sh /tmp/base.sh /tmp/generalize.sh /tmp/build-password /run/spike/; rm -f /tmp/build-password")
        for step, record in (("findings", "findings.txt"), ("base", "scripts.txt"), ("generalize", "scripts.txt")):
            if step == "generalize" and way == "http":
                harden_image(run, facts)
            code, said = packer(run, f"sudo -n sh /run/spike/guest.sh {step}", timeout=1500)
            (OUT / record).write_text(packer(run, f"cat /run/spike/{record}")[1])
            if code:
                raise Stop(f"guest.sh {step} stopped: {said.strip()[-500:]}")
            say(f"{now()}  {step}: done")
        # The template's own shutdown command. generalize.sh has taken the sudo rule away by now.
        code, said = packer(run, "sudo -S /sbin/shutdown -P now", script=OUT / "password", timeout=60)
        ended = vm.off(3)
        facts["shutdown-command"] = "the build user's password and sudo -S power it off" if ended else f"it didn't power off (exit {code}): {said.strip()[-200:]}"
        run.save(built=True)
    except Stop:
        show(vm)
        raise
    finally:
        vm.off(0)
        output("ssh", "-O", "exit", "-o", f"ControlPath={OUT}/ssh", "x")
        (OUT / "known_hosts").unlink(missing_ok=True)
    return disk


def guestinfo():
    """What a new VM gets, from the console's own module, in the image test boot's mode (ADR 0014)."""
    root = OUT / "guestinfo"
    root.mkdir(exist_ok=True)
    module = {"source": "../../../../tf-config/modules/cloud-init", "hostname": "spike-ci", "ssh_keys": [(OUT / "key.pub").read_text().strip()], "test_disk_gb": spike.CLONE_DISK_GB,
              # As tf-config/test-boot gives them.
              "test_baseline": {"script": "${file(\"%s\")}" % (REPO / "images/check-baseline.py"), "expected": "${jsonencode(yamldecode(file(\"%s\")))}" % (REPO / "images/baselines/ubuntu2604.yml")}}
    (root / "main.tf.json").write_text(json.dumps({"module": {"cloud_init": module}, "output": {"guestinfo": {"value": "${module.cloud_init.guestinfo}", "sensitive": True}}}))
    for command in (["init", "-input=false"], ["apply", "-auto-approve", "-input=false"]):
        code, said = output("terraform", f"-chdir={root}", *command, "-no-color", timeout=120)
        if code:
            raise Stop(f"terraform {command[0]}: {said[-800:]}")
    values = json.loads(output("terraform", f"-chdir={root}", "output", "-json", "guestinfo")[1])
    encoded = {f"guestinfo.{name}": base64.b64encode(values[name].encode()).decode() for name in ("metadata", "userdata")}  # as modules/vm
    return {**encoded, "guestinfo.metadata.encoding": "base64", "guestinfo.userdata.encoding": "base64"}


def make_clone(disk):
    """The image's disk, made bigger, with the stand-in for the host's guestinfo. Nothing else of it is touched."""
    with open(disk, "r+b") as made:
        made.truncate(spike.CLONE_DISK_GB * 2**30)
    loop = sudo("losetup", "--find", "--show", "--partscan", disk).strip()
    at = OUT / "mnt"
    at.mkdir(exist_ok=True)
    (OUT / "rpctool").write_text(RPCTOOL)
    try:
        sudo("udevadm", "settle")
        sudo("mount", f"{loop}p2", at)
        try:
            sudo("install", "-d", "-m", "0700", at / "var/lib/spike-guestinfo")
            for name, value in guestinfo().items():
                (OUT / "value").write_text(value)
                sudo("install", "-m", "0600", OUT / "value", at / "var/lib/spike-guestinfo" / name)
            sudo("rm", "-f", at / "usr/bin/vmware-rpctool")
            sudo("install", "-m", "0755", OUT / "rpctool", at / "usr/bin/vmware-rpctool")
        finally:
            sudo("umount", at)
    finally:
        sudo("losetup", "--detach", loop)


def show(vm):
    """The VM's screen in the log, as text that is a picture: base64 -d turns it back. Nothing here is anyone's."""
    vm.screen("now")
    for name in ("typed", "last", "now"):
        path = OUT / f"{name}.png"
        if path.is_file():
            say(f"--- screen {name} ---\n{base64.b64encode(path.read_bytes()).decode()}\n--- end ---")


def wait_address(run, vm):
    for _ in range(60):
        found = addresses("clone")
        if found:
            return run.save(address=found[0][0])
        time.sleep(5)
    raise Stop("The clone got no address within 5 minutes.")


def clone(run, disk, settings, facts):
    make_clone(disk)
    vm = Vm("clone", disk)
    try:
        say(f"{now()}  Starting the clone")
        run.save(address=None)
        wait_address(run, vm)
        spike.wait_ssh(run)
        # Until the test boot's own unit has reported, or cloud-init is long done.
        for _ in range(60):
            facts["clone-test-boot"] = ssh(run, "sudo cat /var/lib/spike-guestinfo/guestinfo.opworks.test 2> /dev/null")[1].strip() or "it reported nothing"
            if "cloud_init" in facts["clone-test-boot"]:
                break
            time.sleep(5)
        with contextlib.suppress(ValueError):
            facts["clone-baseline"] = json.loads(facts["clone-test-boot"]).get("baseline", "not in the report")
        left = ssh(run, "sudo cat /var/lib/spike-guestinfo/guestinfo.userdata")[1].strip()
        facts["clone-user-data"] = "cloud-init's VMware datasource read it and wrote over it" if len(left) < 10 else "still there after cloud-init"
        spike.check(run, settings, None)
        failed = re.findall(r"^FAIL  (.*)$", (OUT / "clone.txt").read_text(), re.M)
        facts["check-clone"] = f"fails: {'; '.join(failed)}" if failed else "passes"
        hardened(run, facts)
        services(run, facts)
        sources(run, facts)
        pro(run, facts)
        broken(run, facts)
    except Stop:
        show(vm)
        raise
    finally:
        vm.off(0)


def hardened(run, facts):
    """The role's settings take effect at the next start: whether the clone still comes back, and what is then in force."""
    boot = spike.wait_ssh(run)
    ssh(run, "sudo", "systemctl", "reboot")
    try:
        spike.wait_ssh(run, minutes=5, boot=boot)
    except Stop:
        raise Stop("The hardened clone didn't come back within 5 minutes.") from None
    failed = ssh(run, "systemctl --failed --no-legend --plain | cut -d' ' -f1")[1].split()
    facts["hardened-restart"] = f"it came back; failed units: {', '.join(failed) or 'none'}"
    facts["hardened-updates"] = ssh(run, "sudo unattended-upgrade --dry-run --debug 2>&1 | grep -i '^allowed origins'", timeout=600)[1].strip()
    facts.update(re.findall(r"^fact ([\w-]+): (.*)$", ssh(run, "sudo", "sh", "-s", "hardened", script=KIT / "guest.sh")[1], re.M))
    code, said = spike.harden(run)
    facts["hardened-again"] = f"{spike.changes(said)} (exit {code})"
    facts["hardened-firewall"] = ssh(run, "sudo nft list chain inet filter input | grep -E 'policy|dport' | tr -s '\\t\\n' ' '; echo \"; ufw $(systemctl is-active ufw)\"")[1].replace("\n", " ").strip()
    said = ssh(run, "sudo sh -c 'systemctl status --no-pager --lines=15 $(systemctl --failed --no-legend --plain | cut -d\" \" -f1); auditctl -s; ls /etc/ssh/sshd_config.d /etc/netplan /etc/cloud/cloud.cfg.d; ss -tulnH'")[1]
    with open(OUT / "clone.txt", "a") as record:
        record.write(f"\n### the hardened clone after a restart\n{said}\n")


def services(run, facts):
    """Docker, PostgreSQL and its backups, by ansible/playbook.yml as the console's worker runs it, twice, then a restart. No backup is made: that needs the bucket."""
    ssh(run, "sudo", "sh", "-s", "mirror", script=KIT / "guest.sh")
    values = {
        "ansible_user": "engineer", "ansible_ssh_private_key_file": str(OUT / "key"), "instance_name": "spike-ci",
        "ansible_ssh_common_args": f"-F none -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile={OUT / 'known_hosts'}",
        "postgres_app_user": "shop", "postgres_app_databases": ["shop_production"], "postgres_app_password": "{{ lookup('env', 'SHOP_DB_PASSWORD') }}",
        "backup_agent_method": "pg_dump", "backup_agent_interval": "weekly", "backup_agent_at": "03:00", "backup_agent_databases": ["shop_production"],
    }
    listing = {**{role: {"hosts": [run["address"]]} for role in ("docker", "postgres", "backup_agent")}, "_meta": {"hostvars": {run["address"]: values}}}
    inventory = OUT / "inventory"  # a script, the one kind that ansible/ansible.cfg takes
    inventory.write_text(f"#!/bin/sh\ncat <<'LISTING'\n{json.dumps(listing)}\nLISTING\n")
    inventory.chmod(0o700)
    env = spike.clean_env(ANSIBLE_CONFIG=str(REPO / "ansible/ansible.cfg"), SHOP_DB_PASSWORD=secrets.token_hex(16), OP_WORKS_BACKUP_BUCKET="example", OP_WORKS_BACKUP_WRITER_KEY="{}", OP_WORKS_AGE_RECIPIENT="age1" + "q" * 58)
    for name, options in (("services-check-first", ["--check"]), ("services-install", []), ("services-again", [])):
        code, said = output("ansible-playbook", "-i", inventory, REPO / "ansible/playbook.yml", *options, timeout=1200, env=env)
        facts[name] = f"{spike.changes(said)} (exit {code})"
        if code:
            say(said[-3000:])

    def asked(step):
        facts.update(re.findall(r"^fact ([\w-]+): (.*)$", ssh(run, "sudo", "sh", "-s", step, script=KIT / "guest.sh", timeout=300)[1], re.M))

    asked("services")
    boot = spike.wait_ssh(run)
    ssh(run, "sudo", "systemctl", "reboot")
    spike.wait_ssh(run, minutes=5, boot=boot)
    asked("services_restarted")


def sources(run, facts):
    """Whether a first boot writes the apt sources again: with what base.sh put in the image, and without it. They are set to fleet-cmdb's baseline (B3) before each."""
    listed = "sed -n 's/^\\(Suites\\|Components\\): *//p' /etc/apt/sources.list.d/*.sources | tr ' ' '\\n' | sort -u | tr '\\n' ' '"
    settings = "/etc/cloud/cloud.cfg.d"
    for name, change in {
        "sources-preserved": f"test -f {settings}/90-apt-sources.cfg",
        "sources-no-file": f"rm {settings}/90-apt-sources.cfg",
    }.items():
        code, before = ssh(run, f"sudo sh -ec \"{change}; sed -i -e 's/ resolute-backports//' -e 's/ multiverse//' /etc/apt/sources.list.d/ubuntu.sources; cloud-init clean\"; {listed}")
        if "backports" in before or "multiverse" in before:
            raise Stop(f"The apt sources couldn't be set (exit {code}): {before.strip()}")
        boot = spike.wait_ssh(run)
        ssh(run, "sudo", "systemctl", "reboot")
        for _ in range(60):  # cloud-init makes new host keys
            (OUT / "known_hosts").unlink(missing_ok=True)
            with contextlib.suppress(Stop):
                spike.wait_ssh(run, minutes=0.1, boot=boot)
                break
        else:
            raise Stop("The clone didn't come back from a second first boot.")
        ssh(run, "cloud-init status --wait", timeout=300)
        after = ssh(run, listed)[1].strip()
        facts[name] = f"{'as the image had them' if after == before.strip() else 'WRITTEN AGAIN'}: {after}"


def pro(run, facts):
    """Whether the Pro client knows the options that UBI-PRO plans. It reads them before it looks for root. Without root or a token, so nothing can be attached."""
    facts["pro-attach-assume-yes"] = ssh(run, "pro attach --assume-yes 2>&1 | tail -n 1")[1].strip()
    facts["pro-detach-assume-yes"] = ssh(run, "pro detach --assume-yes 2>&1 | tail -n 1")[1].strip()
    facts["pro-attach-options"] = " ".join(re.findall(r"--[a-z-]+", ssh(run, "pro attach --help 2>&1")[1]))


def broken(run, facts):
    """What the baseline gate says of an image that has snapd and Ubuntu's backports. Last: the clone is of no use after it."""
    code, said = ssh(run, "sudo sh -ec 'rm -f /etc/apt/preferences.d/90-homelab-no-snapd; sed -i \"0,/^Suites:.*/s//& resolute-backports/\" /etc/apt/sources.list.d/ubuntu.sources; "
                          "apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends snapd > /dev/null 2>&1; echo done'", timeout=600)
    if code or "done" not in said:
        raise Stop(f"snapd couldn't be installed on the clone (exit {code}): {said.strip()[-300:]}")
    facts["broken-baseline"] = ssh(run, "sudo python3 -I /root/check-baseline.py /root/baseline.json", timeout=120)[1].strip()


def questions(run, way):
    """The whole run, its answers in the log, and whether every question got one."""
    password, facts, stopped = secrets.token_hex(16), {}, None
    settings = spike.Settings()
    settings.password = password  # so that the scrubber hides it
    run.save(id="ci", started=time.strftime("%Y-%m-%d"), network="a bridge of its own", host=f"not asked: {output('qemu-system-x86_64', '--version')[1].splitlines()[0]}",
             guest_ids=["not asked: only the ESXi host knows"])
    spike.QUESTIONS.append(QUESTION)
    spike.QUESTIONS.append(SERVICES)
    run.save(iso="ubuntu.iso")
    found = spike.Findings()
    spike.find_iso(found, run)
    if found.failed or not run["signature"].startswith("signed"):
        raise Stop("Ubuntu's list of checksums can't be trusted.")
    spike.make_key()
    (OUT / "password").write_text(password)
    spike.get_iso(run)
    network()
    try:
        disk = build(run, way, password, facts)
        clone(run, disk, settings, facts)
    except Stop as stop:
        stopped = spike.scrub(str(stop), settings)
    with open(OUT / "clone.txt", "a") as record:
        record.writelines(f"\nfact {name}: {' '.join(value.split())}" for name, value in facts.items())
    spike.collect(run, settings, None)
    answers = (OUT / "answers.txt").read_text()
    say(answers.replace("```text\n", "").replace("\n```\n", ""))
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        Path(os.environ["GITHUB_STEP_SUMMARY"]).write_text(f"### Autoinstall over {way}\n\n{answers}")
    missing = re.findall(r"^  ([\w.-]+): no answer$", answers, re.M)
    if stopped or missing:
        raise Stop(f"\nIt couldn't find out everything. {stopped or ''} Without an answer: {', '.join(missing) or 'none'}.")
    say("\nEvery question has an answer.")
    if way == "http":
        given = dict(re.findall(r"^  ([\w.-]+): (.*)$", answers, re.M))
        wrong = [f"{name}: {given.get(name)}" for name, wanted in WANTED.items() if not re.match(wanted, given.get(name, ""))]
        if wrong:
            raise Stop("The image isn't what it should be. " + "; ".join(wrong))
        say("The image is what it should be.")


def main(way):
    os.umask(0o077)
    try:
        with spike.alone():
            questions(spike.Run(), way)
    except Stop as stop:
        say(str(stop))
        return 1
    return 0


if __name__ == "__main__":
    if sys.argv[1:] not in (["cidata"], ["http"]):
        sys.exit("Usage: ci.py cidata|http")
    sys.exit(main(sys.argv[1]))
