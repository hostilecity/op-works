"""images/roles/harden's settings per distribution (UBI-HARDEN): Debian's file is the one its images have always had, and
both distributions set the same names. Only a template is rendered, into a temporary folder: the role itself runs in CI's
containers (infra-ci.yml, "Hardening role in containers")."""
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROLE = Path(__file__).resolve().parents[2] / "images/roles/harden"

SETTINGS = """// Written by the image's hardening role (P3-HARDEN). APT lists add up across files, so {name}'s own patterns in
// 50unattended-upgrades are cleared first (review R94-3): only {name}'s security archive is left. Other updates
// arrive with the next weekly image.
{cleared}
Unattended-Upgrade::Origins-Pattern {{
        "{origin}";
}};
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::Automatic-Reboot "false";
"""


def names(distribution):
    return {line.split(":")[0] for line in (ROLE / f"vars/{distribution}.yml").read_text().splitlines() if line.startswith("harden_")}


class HardenRoleTest(unittest.TestCase):
    maxDiff = None

    def upgrades(self, distribution):
        with tempfile.TemporaryDirectory() as folder:
            play = [{"hosts": "localhost", "connection": "local", "gather_facts": False,
                     "vars_files": [str(ROLE / "defaults/main.yml"), str(ROLE / f"vars/{distribution}.yml")],
                     "tasks": [{"ansible.builtin.set_fact": {"distribution": distribution, "cacheable": True}},  # ansible_facts['distribution']
                               {"ansible.builtin.template": {"src": str(ROLE / "templates/unattended_upgrades.conf.j2"), "dest": f"{folder}/out"}}]}]
            Path(folder, "play.yml").write_text(json.dumps(play))
            done = subprocess.run(["ansible-playbook", "-i", "localhost,", f"{folder}/play.yml"], capture_output=True, text=True, cwd=folder, env={**os.environ, "ANSIBLE_LOCAL_TEMP": folder})
            self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
            return Path(folder, "out").read_text()

    def test_debians_upgrade_settings_are_as_they_were(self):
        self.assertEqual(self.upgrades("Debian"), SETTINGS.format(name="Debian", cleared="#clear Unattended-Upgrade::Origins-Pattern;", origin="origin=Debian,codename=${distro_codename}-security,label=Debian-Security"))

    def test_ubuntu_takes_its_security_pocket_alone(self):
        self.assertEqual(self.upgrades("Ubuntu"), SETTINGS.format(name="Ubuntu", cleared="#clear Unattended-Upgrade::Origins-Pattern;\n#clear Unattended-Upgrade::Allowed-Origins;", origin="origin=Ubuntu,archive=${distro_codename}-security,label=Ubuntu"))

    def test_both_distributions_set_the_same_names(self):
        self.assertTrue(names("Debian"))
        self.assertEqual(names("Debian"), names("Ubuntu"))


if __name__ == "__main__":
    unittest.main()
