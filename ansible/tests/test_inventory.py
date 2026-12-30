"""inventory.py against the repository's own instance and services files, layouts of its own, and the files it must refuse (P4-ROLES)."""
import contextlib
import os
import hashlib
import io
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

import yaml
from ansible.parsing.dataloader import DataLoader
from ansible.plugins.loader import init_plugin_loader
from ansible.template import Templar, trust_as_template

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import inventory  # noqa: E402

HEADER = inventory.FIRST_LINE + "# the console refuses to overwrite a changed file. Change it through the console instead.\n"


def generated(body):
    return f"{HEADER}# checksum: sha256:{hashlib.sha256(body.encode()).hexdigest()}\n\n{body}"


class RepositoryTest(unittest.TestCase):
    def test_reads_the_repositorys_own_files(self):
        """Whatever VMs main has, none once every one is retired: each host is a tenant's, and the system roots hold none."""
        listing = inventory.inventory()
        hostvars = listing["_meta"]["hostvars"]
        self.assertTrue(all(v["instance_tenant"] for v in hostvars.values()))
        self.assertFalse(any(group.startswith(("tenant_legacy_network", "tenant_legacy_host")) for group in listing))


class LayoutTest(unittest.TestCase):
    """A tf-config of the test's own: main's VMs change with every request, move and retire, so none is named here."""

    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.original = inventory.TF_CONFIG
        inventory.TF_CONFIG = self.dir

    def tearDown(self):
        inventory.TF_CONFIG = self.original
        shutil.rmtree(self.dir)

    def vm(self, root, name, services=None, dns_name=None):
        (self.dir / root).mkdir(parents=True, exist_ok=True)
        (self.dir / root / f"instance_{name}.tf").write_text(f'module "{name}" {{\n  dns_name = "{dns_name}"\n}}\n' if dns_name else f'module "{name}" {{}}\n')
        if services is not None:
            (self.dir / root / f"instance_{name}.services.yml").write_text(generated(services))

    def test_volumes(self):
        """Each volume the instance file attaches, by name and SCSI unit, in unit order (VOLUME-DISKS)."""
        root = self.dir / "tenants/app"
        root.mkdir(parents=True)
        (root / "instance_web.tf").write_text('module "web" {\n  name = "web"\n\n  volume_units = {\n    uploads = 3\n    data    = 1\n  }\n  volume_paths = {\n    uploads = x\n  }\n}\n')
        (root / "instance_db.tf").write_text('module "db" {}\n')
        hostvars = inventory.inventory()["_meta"]["hostvars"]
        self.assertEqual(hostvars["web-vm.hostilecity.net"]["instance_volumes"], [{"name": "data", "unit": 1}, {"name": "uploads", "unit": 3}])
        self.assertEqual(hostvars["db-vm.hostilecity.net"]["instance_volumes"], [])
        for units, words in (("data = 7", "isn't as the console writes it"), ("data = 1\n    logs = 1", "share a name or a unit"), ("Data = 1", "isn't as the console writes it"),
                             ("data = 1\n    data = 2", "share a name or a unit"), ("data = var.x", "isn't as the console writes it")):
            (root / "instance_web.tf").write_text(f'module "web" {{\n  volume_units = {{\n    {units}\n  }}\n}}\n')
            with contextlib.redirect_stderr(io.StringIO()) as err:
                hostvars = inventory.inventory()["_meta"]["hostvars"]
            self.assertRegex(hostvars["web-vm.hostilecity.net"]["instance_volumes_refused"], words)
            self.assertEqual(hostvars["web-vm.hostilecity.net"]["instance_volumes"], [])
            self.assertIn(words, err.getvalue())
            self.assertEqual(hostvars["db-vm.hostilecity.net"]["instance_volumes"], [])  # every other host as it was

    def test_a_service_that_isnt_for_the_hosts_system_is_refused_there_alone(self):
        """UBI-ROLES: the host's image family is its guest ID's, and a role says which it installs on."""
        self.vm("tenants/app", "web", "docker: {}\nplausible:\n  hostname: stats.example.net\n")
        self.vm("tenants/app", "db", "docker: {}\n")
        root = self.dir / "tenants/app"
        for guest, refused in (("ubuntu64Guest", {"plausible": "Plausible isn't available on Ubuntu 26.04 LTS yet"}), ("debian11_64Guest", None), ("otherGuest", None)):
            for name in ("web", "db"):
                (root / f"instance_{name}.tf").write_text(f'module "{name}" {{\n  guest_id    = "{guest}"\n}}\n')
            listing = inventory.inventory()
            hostvars = listing["_meta"]["hostvars"]
            self.assertEqual(hostvars["web-vm.hostilecity.net"].get("instance_services_refused"), refused, guest)
            self.assertNotIn("instance_services_refused", hostvars["db-vm.hostilecity.net"])
            self.assertEqual(listing.get("services_refused"), {"hosts": ["web-vm.hostilecity.net"]} if refused else None)
            self.assertEqual(listing["plausible"]["hosts"], ["web-vm.hostilecity.net"])  # its other uses go on

    def test_the_playbook_stops_before_a_refused_service_only(self):
        play = yaml.safe_load((inventory.ANSIBLE / "playbook.yml").read_text())[0]
        self.assertEqual((play["hosts"], play["tags"]), ("services_refused", "always"))
        init_plugin_loader()
        for tags, words in ((["all"], ["a", "b"]), (["docker"], []), (["docker", "plausible"], ["a"])):
            given = {"instance_services_refused": {"plausible": "a", "github_runner": "b"}, "ansible_run_tags": tags}
            found = Templar(loader=DataLoader(), variables=given).template(trust_as_template(play["tasks"][0]["vars"]["refused"]))
            self.assertEqual(found, words, tags)

    def test_a_placement_on_a_host_whose_volumes_were_refused_fails_that_host_alone(self):
        """VOLUME-ROLES (review of #354): the role refuses it there (instance_volumes_refused); every other host is as it was."""
        root = self.dir / "tenants/app"
        root.mkdir(parents=True)
        (root / "instance_web.tf").write_text('module "web" {\n  volume_units = {\n    data = 7\n  }\n}\n')
        (root / "instance_web.services.yml").write_text(generated("docker:\n  data_root_volume: data\n"))
        self.vm("tenants/app", "db", "docker: {}\n")
        with contextlib.redirect_stderr(io.StringIO()):
            listing = inventory.inventory()
        web = listing["_meta"]["hostvars"]["web-vm.hostilecity.net"]
        self.assertEqual((web["docker_data_root_volume"], web["docker_data_root_volume_path"]), ("data", "/srv/data/docker"))
        self.assertIn("instance_volumes_refused", web)
        self.assertEqual(sorted(listing["docker"]["hosts"]), ["db-vm.hostilecity.net", "web-vm.hostilecity.net"])
        self.assertEqual(listing["_meta"]["hostvars"]["db-vm.hostilecity.net"]["instance_catalog_folders"], ["docker", "plausible", "postgresql"])
        (root / "instance_web.services.yml").write_text(generated("docker:\n  data_root_volume: Data\n"))
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaisesRegex(inventory.Refused, "isn't one of the instance's volumes"):
            inventory.inventory()  # not a volume's name at all: the file is wrong, as before

    def test_catalog_placements(self):
        """Each placeable path as ServiceCatalog checks it (review of #354)."""
        spec = {"type": "volume", "fixed": True, "default_path": "/opt/a", "folder": "a"}
        inventory.check_placements({"a": {"inputs": {"x": spec}}, "b": {"inputs": {"y": dict(spec, folder="b/c")}}})
        for changed, words in (({"fixed": False}, "must be fixed"), ({"required": True}, "must be fixed"), ({"default_path": "/opt/../etc"}, "absolute path"),
                               ({"default_path": "opt"}, "absolute path"), ({"folder": "../x"}, "relative path"), ({"folder": "/x"}, "relative path")):
            with self.assertRaisesRegex(inventory.Refused, words):
                inventory.check_placements({"a": {"inputs": {"x": dict(spec, **changed)}}})
        for other in ("a", "a/b"):
            with self.assertRaisesRegex(inventory.Refused, "inside it"):
                inventory.check_placements({"a": {"inputs": {"x": spec}}, "b": {"inputs": {"y": dict(spec, folder=other)}}})

    def test_no_vms_at_all(self):
        (self.dir / "projects/network").mkdir(parents=True)
        (self.dir / "tenants").mkdir()
        self.assertEqual(inventory.inventory(), {"_meta": {"hostvars": {}}})

    def test_groups_hosts_by_service_and_tenant(self):
        postgres = ("docker: {}\npostgres:\n  app_user: app\n  app_databases:\n  - app_staging\n  - app_staging_cable\n"
                    "  app_password:\n    secret: APP_STAGING_DB_PASSWORD\n  kamal_network: kamal\n  kamal_subnet: 172.30.5.0/24\n")
        self.vm("tenants/app", "stg-app", postgres)
        self.vm("tenants/app", "sandbox")
        self.vm("projects/platform", "lb", "docker: {}\n", dns_name="lb")
        self.vm("projects/home", "security", "docker: {}\n")
        self.vm("projects/network", "nope")
        listing = inventory.inventory()
        self.assertEqual(sorted(listing["docker"]["hosts"]), ["lb.hostilecity.net", "security-vm.hostilecity.net", "stg-app-vm.hostilecity.net"])
        self.assertEqual(listing["postgres"]["hosts"], ["stg-app-vm.hostilecity.net"])
        self.assertEqual(sorted(listing["tenant_app"]["hosts"]), ["sandbox-vm.hostilecity.net", "stg-app-vm.hostilecity.net"])
        self.assertEqual(listing["tenant_legacy_platform"]["hosts"], ["lb.hostilecity.net"])
        hostvars = listing["_meta"]["hostvars"]
        self.assertEqual(hostvars["lb.hostilecity.net"]["instance_tenant"], "legacy/platform")
        self.assertFalse(any(group.startswith(("tenant_legacy_network", "tenant_legacy_host")) for group in listing))
        stg = hostvars["stg-app-vm.hostilecity.net"]
        self.assertEqual(stg["postgres_app_databases"], ["app_staging", "app_staging_cable"])
        self.assertEqual(stg["postgres_app_password"], "{{ lookup('env', 'APP_STAGING_DB_PASSWORD') }}")
        self.assertEqual((stg["postgres_kamal_network"], stg["postgres_kamal_subnet"]), ("kamal", "172.30.5.0/24"))
        self.assertNotIn("postgres_kamal_network", hostvars["security-vm.hostilecity.net"])


class AnsiblePythonTest(unittest.TestCase):
    def test_reads_the_python_ansible_runs_on(self):
        from unittest import mock
        out = "ansible [core 2.19.4]\n  python version = 3.13.1 (main, Dec  3 2024) [Clang 16.0.0 (clang-1600.0.26.4)] (%s)\n" % sys.executable
        with mock.patch("subprocess.run", return_value=mock.Mock(stdout=out)):
            self.assertEqual(inventory.ansible_python(), sys.executable)
        with mock.patch("subprocess.run", return_value=mock.Mock(stdout="python version = 3.13 (no path)\n")):
            self.assertIsNone(inventory.ansible_python())
        with mock.patch("subprocess.run", side_effect=FileNotFoundError):
            self.assertIsNone(inventory.ansible_python())
        spaced = "/Users/a b/proj (old)/.venv/bin/python"
        with mock.patch("subprocess.run", return_value=mock.Mock(stdout="  python version = 3.13.1 (main) [Clang] (%s)\n" % spaced)), \
                mock.patch("os.access", return_value=True):
            self.assertEqual(inventory.ansible_python(), spaced)

    def test_reexecutes_once_without_pyyaml(self):
        import subprocess
        script = [sys.executable, "-S", inventory.__file__, "--list"]  # -S: no site-packages, so no PyYAML
        env = dict(os.environ, OP_WORKS_INVENTORY_REEXEC="1")
        guarded = subprocess.run(script, env=env, capture_output=True, text=True)
        self.assertEqual((guarded.returncode, "needs PyYAML" in guarded.stderr), (1, True))
        no_ansible = subprocess.run(script, env=dict(os.environ, PATH="/nonexistent"), capture_output=True, text=True)
        self.assertEqual((no_ansible.returncode, "needs PyYAML" in no_ansible.stderr), (1, True))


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

    def test_refuses_what_ruby_refuses_too(self):
        self.refused(generated("docker: {}\n").replace("Change it through", "Change it via"), "edited by hand")
        self.path.write_bytes(generated("docker: {}\n").replace("\n", "\r\n").encode())
        with self.assertRaises(inventory.Refused):  # CRLF lines aren't the header's
            inventory.host_vars(self.path, inventory.body(self.path), self.entries)
        self.path.write_bytes(b"\xff\xfe")
        with self.assertRaisesRegex(inventory.Refused, "not UTF-8"):
            inventory.body(self.path)
        base = "docker: {}\npostgres:\n  app_user: a\n  app_password: {secret: A_PW}\n  kamal_network: k\n"
        for subnet in ("127.0.0.0/24", "169.254.1.0/24", "192.0.2.0/24", "198.18.0.0/24"):
            self.refused(generated(base + f"  app_databases: [a]\n  kamal_subnet: {subnet}\n"), "valid subnet24")
        self.refused(generated(base + "  app_databases: [{a: 1}]\n  kamal_subnet: 10.0.0.0/24\n"), "valid identifiers")

    def test_placeable_paths(self):
        """VOLUME-ROLES: a placeable path names one of the instance's volumes, or is left out for the system disk; each gives
        <role>_<input>_path, so the role takes the path the catalog says."""
        good = "docker:\n  data_root_volume: data\npostgres:\n  app_user: a\n  app_password: {secret: A_PW}\n  app_databases: [a]\n  data_volume: data\n"
        self.path.write_text(generated(good))
        found, _ = inventory.host_vars(self.path, inventory.body(self.path), self.entries, ["data", "logs"])
        self.assertEqual((found["docker_data_root_volume"], found["docker_data_root_volume_path"], found["postgres_data_volume"], found["postgres_data_volume_path"]),
                         ("data", "/srv/data/docker", "data", "/srv/data/postgresql/17"))
        self.path.write_text(generated("docker: {}\npostgres:\n  app_user: a\n  app_password: {secret: A_PW}\n  app_databases: [a]\n"))
        found, _ = inventory.host_vars(self.path, inventory.body(self.path), self.entries, [])
        self.assertEqual((found["docker_data_root_volume_path"], found["postgres_data_volume_path"]), ("/var/lib/docker", "/opt/postgres/data"))
        self.assertNotIn("postgres_data_volume", found)
        self.path.write_text(generated(good))
        with self.assertRaisesRegex(inventory.Refused, "docker.data_root_volume isn't one of the instance's volumes"):
            inventory.host_vars(self.path, inventory.body(self.path), self.entries, ["logs"])
        self.refused(generated(good.replace("data_root_volume: data", "data_root_volume: [data]")), "isn't one of the instance's volumes")

    def test_runner_inputs(self):
        """RUNNER-REGISTRATION-SCOPE: one target (an organization or one repository), a count of runners up to the entry's
        max, the shared labels, and a user that is never root or a name the entry reserves."""
        good = "docker: {}\ngithub_runner:\n  target: org:example-org\n  runners: 3\n  labels: [deploy]\n  user: runner\n"
        self.path.write_text(generated(good))
        found, roles = inventory.host_vars(self.path, inventory.body(self.path), self.entries)
        self.assertEqual((found["github_runner_target"], found["github_runner_runners"], found["github_runner_labels"], found["github_runner_user"], roles),
                         ("org:example-org", 3, ["deploy"], "runner", ["docker", "github_runner"]))
        self.path.write_text(generated(good.replace("org:example-org", "repo:example-org/web-app").replace("  user: runner\n", "")))
        found, _ = inventory.host_vars(self.path, inventory.body(self.path), self.entries)
        self.assertEqual(found["github_runner_target"], "repo:example-org/web-app")
        self.assertNotIn("github_runner_user", found)
        self.refused(generated(good.replace("deploy", "Op_CI")), "valid labels")
        for target in ("example-org", "org:example-org/web-app", "repo:example-org", "user:jane-doe", "org:-bad"):
            self.refused(generated(good.replace("org:example-org", target)), "valid runner_target")
        for runners in ("0", "21", "'2'", "true"):
            self.refused(generated(good.replace("runners: 3", f"runners: {runners}")), "valid count")
        for user in ("root", "postgres", "cloudflared", "Runner", "9runner", "a" * 33):
            self.refused(generated(good.replace("user: runner", f"user: {user}")), "valid unix_user")
        self.refused(generated(good.replace("  runners: 3\n", "")), "github_runner.runners is required")
        self.refused(generated(good + "  registration_token: {secret: RUNNER_TOKEN}\n"), "has no input registration_token")

    def test_plausible(self):
        """PLAUSIBLE-SERVICE: the hostname it is opened at, and its data on the system disk or a volume."""
        good = "docker: {}\nplausible:\n  hostname: stats.example.com\n"
        self.path.write_text(generated(good))
        found, roles = inventory.host_vars(self.path, inventory.body(self.path), self.entries)
        self.assertEqual((found["plausible_hostname"], found["plausible_data_volume_path"], roles), ("stats.example.com", "/opt/plausible", ["docker", "plausible"]))
        self.path.write_text(generated(good + "  data_volume: data\n"))
        found, _ = inventory.host_vars(self.path, inventory.body(self.path), self.entries, ["data"])
        self.assertEqual(found["plausible_data_volume_path"], "/srv/data/plausible")
        for bad in ("https://stats.example.com", "stats.example.com:8000", "Stats.example.com", "stats", "'*.example.com'", '"stats.example.com\\nX: y"', "[stats.example.com]", '"stats.example.com\\n"'):
            self.refused(generated(good.replace("stats.example.com", bad)), "valid hostname")
        self.path.write_text(generated("docker: {}\nplausible: {}\n"))  # opened at the instance's own address
        found, _ = inventory.host_vars(self.path, inventory.body(self.path), self.entries)
        self.assertNotIn("plausible_hostname", found)
        self.refused(generated(good.replace("docker: {}\n", "")), "plausible needs docker on the same host")

    def test_fleet_agent(self):
        """FLEET-AGENT-SERVICE: the agent is a service Ansible installs, its token never in the file. Its one input is the
        release chosen at install (owner, 2026-12-17), the role's fleet_agent_version; a file from before has none."""
        self.path.write_text(generated("fleet_agent: {}\n"))
        found, roles = inventory.host_vars(self.path, inventory.body(self.path), self.entries)
        self.assertEqual((found, roles), ({}, ["fleet_agent"]))
        self.path.write_text(generated("fleet_agent:\n  version: 0.2.0\n"))
        found, roles = inventory.host_vars(self.path, inventory.body(self.path), self.entries)
        self.assertEqual((found, roles), ({"fleet_agent_version": "0.2.0"}, ["fleet_agent"]))
        for bad in ("v0.2.0", "'1.3.0-rc.1'", "0.2", "[0.2.0]"):
            self.refused(generated(f"fleet_agent:\n  version: {bad}\n"), "valid release")

    def test_backup_inputs(self):
        good = ("docker: {}\npostgres:\n  app_user: a\n  app_password: {secret: A_PW}\n  app_databases: [a]\n  kamal_network: k\n"
                "  kamal_subnet: 10.0.0.0/24\nbackup_agent:\n  method: pgbackrest\n  databases: [a]\n  interval: weekly\n  at: '02:30'\n"
                "  keep_full: 4\n")
        self.path.write_text(generated(good))
        found, roles = inventory.host_vars(self.path, inventory.body(self.path), self.entries)
        self.assertEqual([found[f"backup_agent_{k}"] for k in ("method", "interval", "at", "keep_full")], ["pgbackrest", "weekly", "02:30", 4])
        self.assertIn("backup_agent", roles)
        self.refused(generated(good.replace("pgbackrest", "restic")), "valid choice")
        self.refused(generated(good.replace("'02:30'", "'24:00'")), "valid time")
        self.refused(generated(good.replace("keep_full: 4", "keep_full: 0")), "valid count")
        self.refused(generated(good.replace("keep_full: 4", "keep_full: 'four'")), "valid count")
        self.refused(generated(good.replace("keep_full: 4", "keep_full: true")), "valid count")

    def test_tunnel_inputs(self):
        """CLOUDFLARE-TUNNEL-SERVICE: a tunnel's name, and its routes, each a hostname, an instance, a port and a scheme."""
        good = ("cloudflare_tunnel:\n  tunnel_name: apps\n  routes:\n  - {hostname: shadetree.hostilecity.net, vm: prod-shadetree, port: 443, scheme: https}\n"
                "  - {hostname: fleet.hostilecity.net, vm: fleet-api, port: 8080, scheme: http}\n")
        self.path.write_text(generated(good))
        found, roles = inventory.host_vars(self.path, inventory.body(self.path), self.entries)
        self.assertEqual(roles, ["cloudflare_tunnel"])
        self.assertEqual(found["cloudflare_tunnel_tunnel_name"], "apps")
        self.assertEqual([r["hostname"] for r in found["cloudflare_tunnel_routes"]], ["shadetree.hostilecity.net", "fleet.hostilecity.net"])
        self.path.write_text(generated("cloudflare_tunnel:\n  tunnel_name: apps\n"))
        self.assertEqual(inventory.host_vars(self.path, inventory.body(self.path), self.entries)[0], {"cloudflare_tunnel_tunnel_name": "apps"})
        self.refused(generated(good.replace("apps", "Apps")), "valid label")
        self.refused(generated(good.replace("fleet.hostilecity.net", "shadetree.hostilecity.net")), "valid routes")
        self.refused(generated(good.replace("fleet.hostilecity.net", "'*.hostilecity.net'")), "valid routes")
        self.refused(generated(good.replace("port: 8080", "port: 70000")), "valid routes")
        self.refused(generated(good.replace("port: 8080", "port: true")), "valid routes")
        self.refused(generated(good.replace("scheme: http}", "scheme: tcp}")), "valid routes")
        self.refused(generated(good.replace("vm: fleet-api", "vm: Fleet")), "valid routes")
        self.refused(generated(good.replace(", scheme: http}", ", scheme: http, path: /}")), "valid routes")
        self.refused(generated("cloudflare_tunnel:\n  tunnel_name: apps\n  routes: []\n"), "valid routes")
        self.refused(generated("cloudflare_tunnel:\n  tunnel_name: apps\n  routes: [x]\n"), "valid routes")

    def test_tunnel_origins(self):
        """Each route reaches its instance by the name the inventory gives it, or <vm>-vm.<zone> for one that isn't there."""
        original = inventory.TF_CONFIG
        root = self.dir / "tenants" / "apps"
        root.mkdir(parents=True)
        for vm, dns in (("cloudflared", None), ("lb", "lb")):
            (root / f"instance_{vm}.tf").write_text(f'module "{vm}" {{\n  dns_name = "{dns}"\n}}\n' if dns else f'module "{vm}" {{}}\n')
        (root / "instance_cloudflared.tunnel.tf").write_text('module "tunnel_cloudflared" {}\n')
        (root / "instance_cloudflared.services.yml").write_text(generated(
            "cloudflare_tunnel:\n  tunnel_name: apps\n  routes:\n  - {hostname: a.hostilecity.net, vm: lb, port: 443, scheme: https}\n"
            "  - {hostname: b.hostilecity.net, vm: gone, port: 80, scheme: http}\n"))
        inventory.TF_CONFIG = self.dir
        try:
            listing = inventory.inventory()
            self.assertEqual(sorted(listing["_meta"]["hostvars"]), ["cloudflared-vm.hostilecity.net", "lb.hostilecity.net"])  # the tunnel file is no host
            routes = listing["_meta"]["hostvars"]["cloudflared-vm.hostilecity.net"]["cloudflare_tunnel_routes"]
            self.assertEqual([r["origin"] for r in routes], ["lb.hostilecity.net", "gone-vm.hostilecity.net"])
            self.assertEqual(listing["cloudflare_tunnel"]["hosts"], ["cloudflared-vm.hostilecity.net"])
        finally:
            inventory.TF_CONFIG = original

    def test_each_instance_in_its_own_zone(self):
        """A host's name is its record's, in the zone its file names, and so is a route's origin. The first instance in a
        second zone was looked for in the first one's (request #435)."""
        original = inventory.TF_CONFIG
        root = self.dir / "tenants" / "apps"
        root.mkdir(parents=True)
        (root / "instance_cloudflared.tf").write_text('module "cloudflared" {\n  dns_zone = "example.net"\n}\n')
        (root / "instance_stats.tf").write_text('module "stats" {\n  dns_zone         = "example.org"\n}\n')
        (root / "instance_shop.tf").write_text('module "shop" {\n  dns_zone = "example.org"\n  dns_name = "store"\n}\n')
        (root / "instance_old.tf").write_text('module "old" {}\n')
        (root / "instance_cloudflared.services.yml").write_text(generated(
            "cloudflare_tunnel:\n  tunnel_name: apps\n  routes:\n  - {hostname: a.example.net, vm: stats, port: 80, scheme: http}\n"
            "  - {hostname: b.example.net, vm: shop, port: 80, scheme: http}\n"))
        inventory.TF_CONFIG = self.dir
        try:
            hostvars = inventory.inventory()["_meta"]["hostvars"]
            self.assertEqual({host: v["instance_name"] for host, v in hostvars.items()},
                             {"cloudflared-vm.example.net": "cloudflared", "stats-vm.example.org": "stats", "store.example.org": "shop", "old-vm.hostilecity.net": "old"})
            self.assertEqual([r["origin"] for r in hostvars["cloudflared-vm.example.net"]["cloudflare_tunnel_routes"]], ["stats-vm.example.org", "store.example.org"])
            for given in ("var.zone", "null", '"not a zone"', '"example.org" # its own'):
                (root / "instance_old.tf").write_text(f'module "old" {{\n  dns_zone = {given}\n}}\n')
                with self.assertRaisesRegex(inventory.Refused, "instance_old.tf: dns_zone isn't a zone's name"):
                    inventory.inventory()
            (root / "instance_old.tf").unlink()
            (self.dir / "tenants" / "web").mkdir()
            (self.dir / "tenants/web/instance_stats.tf").write_text('module "stats" {\n  dns_zone = "example.net"\n}\n')
            with self.assertRaisesRegex(inventory.Refused, "stats-vm.example.net is already apps's"):  # one name, two zones
                inventory.inventory()
        finally:
            inventory.TF_CONFIG = original

    def test_main_refuses_cleanly(self):
        original = inventory.TF_CONFIG
        project = self.dir / "projects" / "fleet"
        project.mkdir(parents=True)
        (project / "instance_xy.tf").write_text('module "x" {}\n')
        (project / "instance_xy.services.yml").write_text(generated("docker: [unclosed\n"))
        inventory.TF_CONFIG = self.dir
        try:
            self.assertEqual(inventory.main(["inventory.py", "--list"]), 1)
            (project / "instance_xy.services.yml").write_text(generated("docker: {}\n"))
            with contextlib.redirect_stdout(io.StringIO()) as out:
                self.assertEqual(inventory.main(["inventory.py", "--host", "xy-vm.hostilecity.net"]), 0)
            self.assertEqual(json.loads(out.getvalue()), {"instance_name": "xy", "instance_tenant": "legacy/fleet", "instance_volumes": [], "instance_catalog_folders": ["docker", "plausible", "postgresql"],
                                                             "docker_data_root_volume_path": "/var/lib/docker"})
        finally:
            inventory.TF_CONFIG = original

    def test_a_legacy_and_a_new_tenant_of_one_name(self):
        """TENANT-RENAME: fleet and legacy/fleet are two tenants, two groups; the system roots hold no hosts."""
        original = inventory.TF_CONFIG
        for root, vm in (("tenants/fleet", "web"), ("tenants/my-app", "api"), ("projects/fleet", "sandbox"), ("projects/network", "nope"), ("projects/host", "nope2")):
            (self.dir / root).mkdir(parents=True)
            (self.dir / root / f"instance_{vm}.tf").write_text('module "x" {}\n')
        inventory.TF_CONFIG = self.dir
        try:
            listing = inventory.inventory()
            self.assertEqual(listing["tenant_fleet"]["hosts"], ["web-vm.hostilecity.net"])
            self.assertEqual(listing["tenant_my_app"]["hosts"], ["api-vm.hostilecity.net"])
            self.assertEqual(listing["tenant_legacy_fleet"]["hosts"], ["sandbox-vm.hostilecity.net"])
            hostvars = listing["_meta"]["hostvars"]
            self.assertEqual({host: v["instance_tenant"] for host, v in hostvars.items()},
                             {"web-vm.hostilecity.net": "fleet", "api-vm.hostilecity.net": "my-app", "sandbox-vm.hostilecity.net": "legacy/fleet"})
            (self.dir / "projects/fleet/instance_web.tf").write_text('module "x" {}\n')
            with self.assertRaisesRegex(inventory.Refused, "web-vm.hostilecity.net is already fleet's"):
                inventory.inventory()
            (self.dir / "projects/fleet/instance_web.tf").unlink()
            (self.dir / "tenants/legacy-fleet").mkdir()
            (self.dir / "tenants/legacy-fleet/instance_db.tf").write_text('module "x" {}\n')
            with self.assertRaisesRegex(inventory.Refused, "can't start with legacy-"):
                inventory.inventory()
        finally:
            inventory.TF_CONFIG = original

    def test_refuses_inputs_outside_the_catalog(self):
        base = "app_user: a\n  app_databases: [a]\n  app_password: {secret: A_PW}\n"
        self.refused(generated("nginx: {}\n"), "isn't a service Ansible installs")
        self.refused(generated("fleet_agent:\n  token: x\n"), "has no input token")
        self.refused(generated(f"docker: {{}}\npostgres:\n  {base}  shell: rm\n"), "has no input shell")
        self.refused(generated("docker: {}\npostgres:\n  app_user: a\n"), "is required")
        self.refused(generated(f"postgres:\n  {base}"), "needs docker")
        self.refused(generated(f"docker: {{}}\npostgres:\n  {base}  kamal_network: kamal\n"), "set together")
        self.refused(generated(f"docker: {{}}\npostgres:\n  {base}  kamal_network: kamal\n  kamal_subnet: 8.8.8.0/24\n"), "valid subnet24")
        self.refused(generated("docker: {}\npostgres:\n  app_user: \"a'; drop\"\n  app_databases: [a]\n  app_password: {secret: A_PW}\n"), "valid identifier")
        self.refused(generated("docker: {}\npostgres:\n  app_user: a\n  app_databases: [a]\n  app_password: hunter2\n"), "valid secret")


if __name__ == "__main__":
    unittest.main()
