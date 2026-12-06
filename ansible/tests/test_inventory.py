"""inventory.py against the repository's own instance and services files, and the files it must refuse (P4-ROLES)."""
import hashlib
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import inventory  # noqa: E402

HEADER = inventory.FIRST_LINE + "# the console refuses to overwrite a changed file. Change it through the console instead.\n"


def generated(body):
    return f"{HEADER}# checksum: sha256:{hashlib.sha256(body.encode()).hexdigest()}\n\n{body}"


class RepositoryTest(unittest.TestCase):
    def test_groups_hosts_by_service_and_project(self):
        listing = inventory.inventory()
        self.assertEqual(sorted(listing["postgres"]["hosts"]), sorted(listing["docker"]["hosts"]))
        self.assertIn("stg-shadetree-vm.hostilecity.net", listing["postgres"]["hosts"])
        self.assertNotIn("sandbox-vm.hostilecity.net", listing["docker"]["hosts"])
        self.assertIn("lb.hostilecity.net", listing["project_platform"]["hosts"])
        stg = listing["_meta"]["hostvars"]["stg-shadetree-vm.hostilecity.net"]
        self.assertEqual(stg["postgres_app_databases"], ["shadetree_staging", "shadetree_staging_cache", "shadetree_staging_queue", "shadetree_staging_cable"])
        self.assertEqual(stg["postgres_app_password"], "{{ lookup('env', 'SHADETREE_STAGING_DB_PASSWORD') }}")
        self.assertEqual((stg["postgres_kamal_network"], stg["postgres_kamal_subnet"]), ("kamal", "172.30.5.0/24"))
        self.assertNotIn("postgres_kamal_network", listing["_meta"]["hostvars"]["security-vm.hostilecity.net"])


class RefusalTest(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.path = self.dir / "instance_x.services.yml"
        self.entries = inventory.catalog()

    def tearDown(self):
        shutil.rmtree(self.dir)

    def refused(self, text, message):
        self.path.write_text(text)
        with self.assertRaisesRegex(inventory.Refused, message):
            inventory.host_vars(self.path, inventory.body(self.path), self.entries)

    def test_refuses_files_the_console_did_not_write_or_that_were_edited(self):
        self.refused("docker: {}\n", "not generated")
        self.refused(generated("docker: {}\n").replace("docker: {}", "docker: {} "), "edited by hand")

    def test_refuses_inputs_outside_the_catalog(self):
        base = "app_user: a\n  app_databases: [a]\n  app_password: {secret: A_PW}\n"
        self.refused(generated("nginx: {}\n"), "isn't a service Ansible installs")
        self.refused(generated("fleet_agent: {}\n"), "isn't a service Ansible installs")
        self.refused(generated(f"docker: {{}}\npostgres:\n  {base}  shell: rm\n"), "has no input shell")
        self.refused(generated("docker: {}\npostgres:\n  app_user: a\n"), "is required")
        self.refused(generated(f"postgres:\n  {base}"), "needs docker")
        self.refused(generated(f"docker: {{}}\npostgres:\n  {base}  kamal_network: kamal\n"), "set together")
        self.refused(generated(f"docker: {{}}\npostgres:\n  {base}  kamal_network: kamal\n  kamal_subnet: 8.8.8.0/24\n"), "valid subnet24")
        self.refused(generated("docker: {}\npostgres:\n  app_user: \"a'; drop\"\n  app_databases: [a]\n  app_password: {secret: A_PW}\n"), "valid identifier")
        self.refused(generated("docker: {}\npostgres:\n  app_user: a\n  app_databases: [a]\n  app_password: hunter2\n"), "valid secret")


if __name__ == "__main__":
    unittest.main()
