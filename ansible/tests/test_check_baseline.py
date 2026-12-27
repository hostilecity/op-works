"""images/check-baseline.py (UBI-GATES): what the image test boot's baseline gate finds, on a machine made of files. The
Ubuntu files are as fleet-security's agent has them from a real 26.04 system (its agent/tests/fixtures/ubuntu)."""
import contextlib
import importlib.util
import io
import json
import re
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import yaml

IMAGES = Path(__file__).resolve().parents[2] / "images"
SPEC = importlib.util.spec_from_file_location("check_baseline", IMAGES / "check-baseline.py")
check = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(check)

UBUNTU_SOURCES = """# Written by the image's hardening role
Types: deb
URIs: http://archive.ubuntu.com/ubuntu/
Suites: resolute resolute-updates
Components: main restricted universe
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb deb-src
URIs: http://security.ubuntu.com/ubuntu/
Suites: resolute-security
Components: main restricted
 universe
"""
DEBIAN_SOURCES = """# deb cdrom:[Debian GNU/Linux 13.2.0 _Trixie_ - Official amd64 NETINST]/ trixie contrib main
deb http://deb.debian.org/debian/ trixie main non-free-firmware
deb-src http://deb.debian.org/debian/ trixie main
deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] http://deb.debian.org/debian-security trixie-security main # updates
deb http://deb.debian.org/debian/ trixie-updates main
"""
NEEDRESTART = """#$nrconf{restart} = 'i';
$nrconf{'nagios-status'}->{sessions} = 0;
if(-d q(/etc/needrestart/conf.d)) {
      foreach my $fn (sort </etc/needrestart/conf.d/*.conf>) {
	      print STDERR "$LOGPREF eval $fn\\n" if($nrconf{verbosity} > 1);
      }
}
"""
HOOK = """# Call needrestart after package upgrades
DPkg::Post-Invoke {"test -x /usr/lib/needrestart/apt-pinvoke && /usr/lib/needrestart/apt-pinvoke -m u || true"; };
"""
APT = """APT "";
APT::Periodic "";
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
Unattended-Upgrade "";
Unattended-Upgrade::Origins-Pattern "";
Unattended-Upgrade::Origins-Pattern:: "origin=Ubuntu,archive=${distro_codename}-security,label=Ubuntu";
Unattended-Upgrade::Origins-Pattern:: "origin=Ubuntu,archive=${distro_codename},label=Ubuntu";
"""
SOURCES = "/etc/apt/sources.list.d/ubuntu.sources"
DROP_IN = "/etc/needrestart/conf.d/90-homelab.conf"
STATUS = "/var/lib/ubuntu-advantage/status.json"
MODE = "/etc/needrestart/needrestart.conf"


class Machine(check.Machine):
    def __init__(self, files, packages=(), apt="", targets=None, units=None):
        self.files, self.packages, self.apt, self.targets, self.units = files, list(packages), apt, targets, units or {}

    def text(self, path):
        text = self.files.get(path)
        if isinstance(text, Exception):
            raise text
        return text

    def names(self, folder):
        prefix = folder.rstrip("/") + "/"
        return sorted({path[len(prefix):].split("/")[0] for path in self.files if path.startswith(prefix)})

    def run(self, *command, allowed=(0,)):
        match command[0]:
            case "apt-get":
                return self.targets or ""
            case "apt-config":
                return self.apt
            case "dpkg-query":
                return "".join(f"{'installed' if name[0] != '-' else 'config-files'} {name.lstrip('-')}\n" for name in self.packages)
            case "systemctl":
                return self.units.get(command[1:], {"is-enabled": "enabled", "is-active": "active"}[command[1]]) + "\n"


def baseline(family):
    return yaml.safe_load((IMAGES / f"baselines/{family}.yml").read_text())


def ubuntu(files=None, packages=(), **others):
    """A machine as the image's own should be, but for what is given."""
    return Machine({
        "/etc/os-release": 'PRETTY_NAME="Ubuntu 26.04.1 LTS"\nVERSION_ID="26.04"\nID=ubuntu\nID_LIKE=debian\n',
        "/etc/apt/sources.list": "# Ubuntu sources have moved\n",
        SOURCES: UBUNTU_SOURCES,
        MODE: NEEDRESTART,
        DROP_IN: "$nrconf{restart} = 'l';\n",
        "/etc/apt/apt.conf.d/99needrestart": HOOK,
        STATUS: '{"attached": false, "services": []}',
        "/proc/swaps": "Filename\tType\tSize\tUsed\tPriority\n/swapfile file 2097148 0 -2\n",
        "/etc/fstab": "# made by the installer\nUUID=1-2 / ext4 defaults 0 1\n/swapfile none swap sw,comment=cloudconfig 0 0\n",
        "/sys/module/apparmor/parameters/enabled": "Y\n",
        **(files or {}),
    }, ["linux-generic", "linux-image-generic", "unattended-upgrades", "-snapd", *packages], **{"apt": APT, **others})


def debian(sources=DEBIAN_SOURCES, **files):
    return Machine({"/etc/apt/sources.list": sources, **files})


class CheckBaseline(unittest.TestCase):
    def found(self, machine, family="ubuntu2604"):
        return list(check.differences(machine, baseline(family)))

    def finds(self, *wanted, files=None, **others):
        self.assertEqual(self.found(ubuntu(files, **others)), list(wanted))

    def test_an_image_as_it_should_be(self):
        self.finds()
        self.assertEqual(self.found(debian(), "debian13"), [])
        self.assertEqual(check.told([]), "ok")

    def test_ubuntus_sources(self):
        self.finds("source resolute-backports from archive.ubuntu.com", files={SOURCES: UBUNTU_SOURCES.replace("resolute-updates", "resolute-updates resolute-backports")})
        self.finds("source resolute multiverse from archive.ubuntu.com", "source resolute-updates multiverse from archive.ubuntu.com",
                   files={SOURCES: UBUNTU_SOURCES.replace("restricted universe\nSigned", "restricted universe multiverse\nSigned")})
        self.finds("source resolute from mirror.example.net", files={"/etc/apt/sources.list": "deb http://jane:secret@mirror.example.net/ubuntu resolute main\n"})
        self.finds("source resolute from file:", files={"/etc/apt/sources.list.d/own.list": "deb [trusted=yes] file:/srv/repo resolute main\n"})
        self.finds("no source of security updates", files={SOURCES: UBUNTU_SOURCES.split("\n\n")[0]})
        # What apt doesn't read: a source that is off, sources of source code, and a file with another name.
        off = "Enabled: no\nTypes: deb\nURIs: http://mirror.example.net\nSuites: resolute\nComponents: main\n"
        self.finds(files={"/etc/apt/sources.list.d/off.sources": off, "/etc/apt/sources.list.d/old.list.save": "deb http://mirror.example.net a b\n",
                          "/etc/apt/sources.list.d/code.sources": off.replace("Enabled: no\n", "").replace("deb", "deb-src")})
        # The two vendor repositories that fleet-security allows.
        self.finds(files={"/etc/apt/sources.list.d/docker.list": "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu resolute stable\n"})

    def test_a_source_at_another_path_or_without_a_signature(self):
        self.finds("source resolute from archive.ubuntu.com/other", files={"/etc/apt/sources.list": "deb http://archive.ubuntu.com/other resolute main\n"})
        for options in ("trusted=yes", "arch=amd64 Allow-Insecure=1"):
            self.finds("source resolute from archive.ubuntu.com needs no signature", files={"/etc/apt/sources.list": f"deb [{options}] http://archive.ubuntu.com/ubuntu resolute main\n"})
        self.finds("source resolute from archive.ubuntu.com needs no signature", "source resolute-updates from archive.ubuntu.com needs no signature", files={SOURCES: UBUNTU_SOURCES.replace("Types: deb\nURIs: http://archive", "Trusted: yes\nTypes: deb\nURIs: http://archive")})
        self.finds(files={"/etc/apt/sources.list": "deb [trusted=no] http://archive.ubuntu.com/ubuntu/ resolute main\n"})

    def test_a_source_that_only_apt_knows(self):
        self.finds("source resolute-proposed from archive.ubuntu.com", targets="http://archive.ubuntu.com/ubuntu|resolute|main\nhttp://archive.ubuntu.com/ubuntu|resolute-proposed|main\n")

    def test_debians_sources(self):
        self.assertEqual(self.found(debian(DEBIAN_SOURCES + "deb http://deb.debian.org/debian sid main\n"), "debian13"), ["source sid from deb.debian.org"])
        self.assertEqual(self.found(debian(DEBIAN_SOURCES[2:]), "debian13"), ["source trixie from cdrom:"])
        self.assertEqual(self.found(debian(DEBIAN_SOURCES + "deb https://packages.example.net trixie main\n"), "debian13"), ["source trixie from packages.example.net"])

    def test_a_source_that_cant_be_read_is_a_difference(self):
        self.finds("couldn't read /etc/apt/sources.list line 2", files={"/etc/apt/sources.list": "\nrpm http://example.net a b\n"})
        self.finds(f"couldn't read {SOURCES}: a source without its type, address or suite", files={SOURCES: "Types: deb\nURIs: http://archive.ubuntu.com\n"})

    def test_packages(self):
        self.finds("snapd installed", packages=["snapd"])
        self.finds("snaps installed: core24 lxd", files={f"/var/lib/snapd/snaps/{name}": "" for name in ("lxd_1.snap", "core24_7.snap", "core24_8.snap", "partial")})
        self.finds("HWE kernel installed: linux-generic-hwe-26.04 linux-image-generic-hwe-26.04", packages=["linux-generic-hwe-26.04", "linux-image-generic-hwe-26.04"])
        bare = ubuntu()
        bare.packages = ["linux-virtual"]
        self.assertEqual(self.found(bare), ["linux-generic not installed", "unattended-upgrades not installed"])

    def test_the_system(self):
        self.finds("the system is ubuntu 26.10", files={"/etc/os-release": "ID=ubuntu\nVERSION_ID=26.10\n"})
        self.finds("the system is unknown", files={"/etc/os-release": None})

    def test_needrestarts_mode_is_read_as_fleet_security_reads_it(self):
        self.finds("needrestart's mode is u, from its apt hook", files={DROP_IN: ""})
        self.finds("needrestart's mode is i, its default", files={DROP_IN: "", "/etc/apt/apt.conf.d/99needrestart": "// apt-pinvoke -m u\n" + HOOK.replace(" -m u", "")})
        self.finds("needrestart's mode is a", files={"/etc/needrestart/conf.d/95-own.conf": '$nrconf{"restart"} = "a"; # why\n'})
        self.finds(files={DROP_IN: "", MODE: NEEDRESTART + "$nrconf{restart} = 'l';\n"})
        # Without the lines of its main file that read the folder, what is there doesn't count.
        self.finds("needrestart's mode is u, from its apt hook", files={MODE: "#$nrconf{restart} = 'i';\n"})
        self.finds("needrestart's mode is nothing: it isn't installed", files={MODE: None})
        for line in ("$nrconf{restart} = 'u';", "  $nrconf{restart} = 'l';", "$nrconf{restart} = 'l' if $x;", "$nrconf{$key} = 'a';", "%nrconf = (restart => 'a');", "delete @nrconf{qw(restart)};"):
            self.finds(f"couldn't read needrestart's mode in {DROP_IN} line 2", files={DROP_IN: f"\n{line}\n"})

    def test_pro(self):
        self.finds("Ubuntu Pro attached", files={STATUS: '{"attached": true}'})
        self.finds(f"no {STATUS}, so whether Ubuntu Pro is attached isn't known", files={STATUS: None})
        for text in ("{", "[]", "{}"):
            self.finds(f"couldn't read {STATUS}", files={STATUS: text})

    def test_automatic_updates(self):
        for left in (APT.replace('Unattended-Upgrade "1"', 'Unattended-Upgrade "0"'), APT.replace('Lists "1"', 'Lists "soon"'), APT + 'APT::Periodic::Enable "0";\n'):
            self.finds("automatic updates are off in apt's settings", apt=left)
        self.finds(apt=APT.replace('Lists "1"', 'Lists "always"').replace('Upgrade "1"', 'Upgrade "12h"'))
        self.finds("apt-daily-upgrade.timer is disabled and inactive", units={("is-enabled", "apt-daily-upgrade.timer"): "disabled", ("is-active", "apt-daily-upgrade.timer"): "inactive"})
        self.finds("apt-daily.timer is unknown and active", units={("is-enabled", "apt-daily.timer"): ""})

    def test_where_updates_install_from(self):
        stock = 'Unattended-Upgrade::Allowed-Origins:: "${distro_id}:${distro_codename}%s";\n'
        self.finds("automatic updates from Ubuntu:resolute-updates", apt=APT + stock % "-updates")
        self.finds(apt=re.sub(r"Unattended-Upgrade::Origins.*\n", "", APT) + stock % "" + stock % "-security")
        self.finds("automatic updates from origin=Ubuntu,archive=resolute-updates", apt=APT + 'Unattended-Upgrade::Origins-Pattern:: "origin=Ubuntu,archive=resolute-updates";\n')
        self.finds("automatic updates from origin=Ubuntu", apt=APT + 'Unattended-Upgrade::Origins-Pattern:: "origin=Ubuntu";\n')
        self.finds("no automatic updates from resolute", apt=re.sub(r".*distro_codename},.*\n", "", APT))

    def test_swap(self):
        self.finds("swap on /swap.img", files={"/swap.img": ""})
        self.finds("swap on /dev/sda3", "/swapfile isn't in use", files={"/proc/swaps": "Filename Type\n/dev/sda3 partition 1 0 -2\n"})
        self.finds("swap on UUID=3-4", files={"/etc/fstab": "UUID=3-4 none swap sw 0 0\n"})

    def test_apparmor(self):
        self.finds("AppArmor is off in the kernel", files={"/sys/module/apparmor/parameters/enabled": None})
        self.finds("apparmor.service is masked", units={("is-enabled", "apparmor.service"): "masked"})

    def test_what_cant_be_read_stops_only_its_own_check(self):
        self.finds("snapd installed", "couldn't read /proc/swaps (PermissionError)", packages=["snapd"], files={"/proc/swaps": check.Unread("/proc/swaps (PermissionError)")})

    def test_a_reason_fits_and_is_plain(self):
        self.assertEqual(check.told(["snapd installed", "source a\"b\\c\n from é"]), "snapd installed; source a?b?c? from ?")
        said = check.told([f"source suite-{number} from mirror.example.net" for number in range(9)])
        self.assertLessEqual(len(said), 190)
        self.assertTrue(said.endswith("; and 5 more"), said)
        self.assertEqual(len(check.told(["x" * 300, "y"])), 190)

    def test_the_real_machine_is_only_read(self):
        real = check.Machine()
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "text"
            path.write_bytes(b"\xff")
            self.assertEqual((real.text(f"{folder}/none"), real.names(f"{folder}/none"), real.names(folder)), (None, [], ["text"]))
            for read in (lambda: real.text(str(path)), lambda: real.text(folder), lambda: real.run("false"), lambda: real.run(f"{folder}/none")):
                self.assertRaises(check.Unread, read)
        self.assertEqual(real.run("sh", "-c", "echo off; exit 3", allowed=range(256)), "off\n")

    def test_what_the_test_boot_gets(self):
        for packages, wanted in ((["snapd"], (1, "snapd installed\n")), ([], (0, "ok\n"))):
            with tempfile.NamedTemporaryFile("w", suffix=".json") as file, mock.patch.object(check, "Machine", lambda: ubuntu(packages=packages)), contextlib.redirect_stdout(io.StringIO()) as said:
                json.dump(baseline("ubuntu2604"), file)
                file.flush()
                self.assertEqual((check.main(file.name), said.getvalue()), wanted)


class Baselines(unittest.TestCase):
    """images/baselines: copied by hand from fleet-security's, so each says from which file and commit (UBI-FLEET)."""

    def test_each_family_has_one_that_names_what_it_was_compared_with(self):
        families = yaml.safe_load((IMAGES.parent / "console/config/image_families.yml").read_text())["shared"]["families"]
        self.assertEqual({path.stem for path in (IMAGES / "baselines").iterdir()}, set(families))
        for key, family in families.items():
            with self.subTest(key):
                named = baseline(key)
                self.assertEqual(named["fleet"], f"server/config/baselines/{family['os']}-{family['release']}.yml")
                self.assertRegex(named["commit"], r"\A[0-9a-f]{40}\Z")
                self.assertEqual(set(named["apt"]), {"hosts", "paths", "suites", "components", "vendor_repositories"})
                # Without it, seven of Ubuntu's eight checks would go without a word.
                self.assertEqual(set(named.get("system", {})), {"distribution", "version_id", "kernel", "needrestart_mode", "automatic_updates", "swap"} if family["os"] == "ubuntu" else set())
                if "system" in named:
                    self.assertEqual((named["system"]["distribution"], named["system"]["version_id"]), (family["os"], family["release"]))


if __name__ == "__main__":
    unittest.main()
