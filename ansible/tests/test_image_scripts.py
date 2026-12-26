"""images/scripts/ (UBI-TEMPLATE): what base.sh and generalize.sh do on Debian, command by command, and what differs on Ubuntu.
Nothing here is changed: every command is a stand-in that only writes itself down, and /etc is a temporary folder."""
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[2] / "images/scripts"
WAIT = "wait-first-boot.sh"
COMMANDS = {"apt-get", "awk", "cat", "chmod", "cloud-init", "find", "grep", "install", "ln", "rm", "sed", "sh", "sleep", "sort", "sync", "systemctl", "timeout", "truncate", "update-grub", "visudo"}

DEBIAN = {
    "base.sh": r"""
apt-get update
apt-get -y full-upgrade
apt-get -y install --no-install-recommends cloud-init cloud-guest-utils open-vm-tools sudo curl ca-certificates gnupg unattended-upgrades minisign systemd-timesyncd
systemctl enable systemd-timesyncd
install -m 0644 /tmp/99-homelab.cfg /etc/cloud/cloud.cfg.d/99-homelab.cfg
systemctl list-unit-files --no-legend --plain ifupdown-wait-online.service
grep -q ifupdown-wait-online
systemctl enable ifupdown-wait-online.service
install -d -m 0755 /etc/sudoers.d
chmod 0440 /etc/sudoers.d/90-packer-build
visudo -cf /etc/sudoers.d/90-packer-build
install -d -m 0755 /etc/ssh/sshd_config.d
cat
== /etc/apt/apt.conf.d/99-build-ipv4
Acquire::ForceIPv4 "true";
== /etc/ssh/sshd_config.d/10-homelab.conf
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
== /etc/sudoers.d/90-packer-build
packer ALL=(ALL) NOPASSWD: ALL
""",
    "generalize.sh": r"""
rm -f /etc/sudoers.d/90-packer-build
rm -f /etc/apt/apt.conf.d/99-build-ipv4
grep -q ipv6\.disable=1 /etc/default/grub
sed -i s/ *ipv6\.disable=1//g /etc/default/grub
update-grub
find /etc/modprobe.d -type f -exec sed -i /^options ipv6 disable=1/d {} +
apt-get -y autoremove --purge
apt-get clean
rm -rf /var/lib/apt/lists/*
truncate -s 0 /etc/machine-id
rm -f /var/lib/dbus/machine-id
ln -s /etc/machine-id /var/lib/dbus/machine-id
rm -f /etc/ssh/ssh_host_*
cloud-init clean --logs --seed
find /var/log -type f -exec truncate -s 0 {} +
rm -rf /tmp/* /var/tmp/* /root/.bash_history
rm -f /var/lib/dhcp/*.leases
cat
systemctl enable remove-build-user.service
sync
== /etc/systemd/system/remove-build-user.service
[Unit]
Description=Remove the Packer build user
ConditionPathExists=/home/packer

[Service]
Type=oneshot
ExecStart=/usr/sbin/userdel -r packer
ExecStartPost=/bin/systemctl disable remove-build-user.service

[Install]
WantedBy=multi-user.target
""",
}


def run(text, os_id="debian", stand_ins=None):
    """The commands that a script runs, in order (a pipe's sorted), and then the files that it writes."""
    unknown = set(re.findall(r"^\s*(?:if |until )?([a-z][\w-]+) (?!=)", re.sub(r"<<'(\w+)'\n.*?\n\1\n", "\n", text, flags=re.S), re.M)) & {"cp", "mv", "dd", "tee", "userdel", "usermod", "curl"}
    assert not unknown, f"no stand-in for {unknown}"
    with tempfile.TemporaryDirectory() as folder:
        top = Path(folder)
        for made in ("bin", "etc/apt/apt.conf.d", "etc/ssh/sshd_config.d", "etc/sudoers.d", "etc/cloud/cloud.cfg.d", "etc/netplan", "etc/systemd/system", "run/cloud-init"):
            (top / made).mkdir(parents=True)
        (top / "etc/os-release").write_text(f'NAME="Some name"\nID={os_id}\n')
        for name in COMMANDS:
            path = top / "bin" / name
            path.write_text(f'#!/bin/sh\necho "{name}${{*:+ $*}}" >> {top}/calls\n' + (stand_ins or {}).get(name, {"cat": "exec /bin/cat", "sh": 'exec /bin/sh "$@"', "timeout": 'shift; exec "$@"'}.get(name, "")) + "\n")
            path.chmod(0o755)
        # Not a path of this machine's is left, but in the commands that only write themselves down.
        moved = re.sub(r"(?<![\w.$])/(etc|run)/", rf"{top}/\1/", text)
        assert not re.search(rf">\s*(?!/dev/null|{top}/)/", moved)
        done = subprocess.run(["/bin/sh", "-fc", moved], env={"PATH": str(top / "bin")}, cwd=top / "run", capture_output=True, text=True, timeout=60)
        calls = (top / "calls").read_text() if (top / "calls").exists() else ""
        written = "".join(f"== /{path.relative_to(top)}\n{path.read_text()}" for path in sorted((top / "etc").rglob("*")) if path.is_file() and path.name != "os-release")
        return done, (calls + written).replace(f"{top}/", "/")


class ImageScripts(unittest.TestCase):
    maxDiff = None

    def ran(self, name, os_id):
        done, said = run((SCRIPTS / name).read_text(), os_id)
        self.assertEqual((done.returncode, done.stderr), (0, ""))
        lines = said.splitlines()
        # The two ends of a pipe start in either order.
        at = next((number for number, line in enumerate(lines) if line == "grep -q ifupdown-wait-online"), None)
        if at and not lines[at - 1].startswith("systemctl list-unit-files"):
            lines[at], lines[at + 1] = lines[at + 1], lines[at]
        return lines

    def differences(self, name):
        debian, ubuntu = self.ran(name, "debian"), self.ran(name, "ubuntu")
        return [line for line in debian if line not in ubuntu], [line for line in ubuntu if line not in debian]

    def test_debian_gets_what_it_always_got(self):
        for name, expected in DEBIAN.items():
            self.assertEqual(self.ran(name, "debian"), expected.strip().splitlines(), name)

    def test_base_sh_keeps_ubuntus_chrony_and_apt_sources(self):
        gone, added = self.differences("base.sh")
        self.assertEqual(gone, [line for line in DEBIAN["base.sh"].splitlines() if "timesyncd" in line])
        self.assertEqual(added, [line.replace("systemd-timesyncd", "chrony") for line in gone] + ["== /etc/cloud/cloud.cfg.d/90-apt-sources.cfg", "apt:", "  preserve_sources_list: true"])

    def test_generalize_sh_writes_the_network_after_cloud_init_clean(self):
        gone, added = self.differences("generalize.sh")
        self.assertEqual(gone, [])
        self.assertEqual(added, [
            "rm -f /etc/cloud/clean.d/99-installer /etc/netplan/*.yaml", "chmod 0600 /etc/netplan/01-homelab.yaml", "rm -f /etc/cloud/cloud.cfg.d/curtin-preserve-sources.cfg",
            "== /etc/hostname", "localhost", "== /etc/netplan/01-homelab.yaml", "network:", "  version: 2", "  ethernets:", "    homelab:", "      match:", '        name: "en*"', "      dhcp4: true", "      dhcp-identifier: mac"])
        ubuntu = self.ran("generalize.sh", "ubuntu")
        self.assertLess(ubuntu.index("cloud-init clean --logs --seed"), ubuntu.index(added[0]))

    def test_the_wait_goes_on_when_cloud_init_says_disabled_and_returns_at_once(self):
        text = (SCRIPTS / WAIT).read_text()
        done, said = run(text, "ubuntu", {"cloud-init": "echo 'status: disabled'; exit 2", "sleep": '[ "$(/usr/bin/wc -l < ../calls)" -lt 6 ] || echo "{}" > cloud-init/result.json'})
        self.assertEqual(done.returncode, 0, done.stderr)
        lines = [line for line in said.splitlines() if not line.startswith("sh ")]
        self.assertTrue(lines[0].startswith("timeout 600 sh -c cloud-init status --wait; "))
        self.assertEqual(lines[1:-1], ["cloud-init status --wait"] + ["sleep 2"] * 3)
        self.assertTrue(said.splitlines()[-1].startswith("systemctl stop apt-daily.timer "))

    def test_the_wait_ends_when_cloud_init_is_stuck(self):
        done, said = run((SCRIPTS / WAIT).read_text(), "ubuntu", {"timeout": '[ "$1" = 600 ] && exit 124; shift; exec "$@"', "cloud-init": "echo 'status: running'"})
        self.assertEqual((done.returncode, done.stderr), (1, "The first boot didn't end within 10 minutes. cloud-init says:\nstatus: running\n"))
        self.assertEqual(said.splitlines()[1:], ["timeout 30 cloud-init status --long", "cloud-init status --long"])


if __name__ == "__main__":
    unittest.main()
