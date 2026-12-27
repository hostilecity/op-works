# UBI-ROLES: service roles say which operating systems they support

Implementation details for the GitHub issue with this key. Requirements: FR-8.7, FR-4.1, AC-8.5. Needs an Ubuntu image that passes its gates (UBI-GATES) for its recorded runs. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md).

## Scope

- **`meta/console.yml` gains `platforms`,** a list of family keys (`[debian13, ubuntu2604]`). A role with no `platforms` supports Debian 13 only, so nothing changes until a role is checked on Ubuntu.
- **`ServiceCatalog` reads and validates it:** every key is a family in `config/image_families.yml`, and the list isn't empty. An unknown key fails the console's boot test and CI, naming the role and the key.
- **`inventory.py`** refuses to apply a role to a host whose family isn't in the role's `platforms` (the host's family comes from the generated instance file), so a hand-edited inventory can't bypass the console.
- **Roles that name Debian change to work by distribution:**
  - `docker`: the repository URL and key use the distribution's name in lower case (from `ansible_facts.distribution`) and its codename, so `download.docker.com/linux/ubuntu resolute`. The key's fingerprint stays pinned.
  - `postgres` (PGDG): `apt.postgresql.org/pub/repos/apt resolute-pgdg`, if PGDG publishes `resolute`; otherwise the role keeps Ubuntu off its `platforms` and says why in its README.
  - `backup_agent`: `age` and `jq` are in Ubuntu's universe; checked in the acceptance run.
  - Every role is grepped for `debian`, `bookworm`, `trixie` and `/etc/network/interfaces`; each hit is either made distribution-aware or keeps the role Debian-only.
- **Each role that adds `ubuntu2604`** gets a recorded run on an Ubuntu test VM in its pull request (or in UBI-ACCEPT for the batch).

## Where it is

- **`platforms`** is in each role's `meta/console.yml`. `docker`, `postgres`, `backup_agent` and `fleet_agent` list both families. `github_runner`, `cloudflare_tunnel` and `plausible` list none, so they are Debian 13's alone. A role that needs another can't list a family the other doesn't.
- **The console** refuses to install a service that doesn't list the instance's family, or to change its settings. Removing it is always possible. An instance whose family isn't known is refused nothing.
- **`inventory.py`** takes the host's family from its guest ID, and names what it refuses in `instance_services_refused`. `playbook.yml`'s first play then stops a run of that service on that host alone. The other playbooks (a backup, a restore) and every other host go on.
- **`postgres`** adds no apt source: it is a container, so PGDG isn't needed. `cloudflare_tunnel` adds Cloudflare's, which isn't on the allow-list, so it stays off Ubuntu until that is decided.
- **The recorded run:** the Ubuntu spike's workflow installs `docker`, `postgres` and `backup_agent` with `playbook.yml` on a clone of an image built from the template, twice, and restarts it. A backup to the bucket, `fleet_agent` and an instance on the ESXi host are UBI-ACCEPT's.

## Edge cases

- **Vendor allow-list.** Only Docker and PGDG may add apt sources (fleet-cmdb decision 13). A role adding any other source fails review and the baseline gate's checks on the instance (UBI-GATES' script, run by UBI-ACCEPT).
- **A role removed from a family later** (a bug found on Ubuntu). Existing Ubuntu instances keep the service, the console shows it as "unsupported on this OS" and refuses changes to it until the role supports the family again.
- **AppArmor** may deny a container; the run's logs are in the acceptance record.
- **Snap-only software.** Nothing may be installed as a snap (B7); a role needing one stays Debian-only.

## Test notes

- ServiceCatalog specs: no `platforms`, a valid list, an empty list, an unknown key.
- `inventory.py`'s tests: the refusal.
- ansible-lint on the changed roles.
