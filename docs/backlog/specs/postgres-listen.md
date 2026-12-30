# POSTGRES-LISTEN: PostgreSQL for apps on other instances

Implementation details for the GitHub issue with this key. Requirements: FR-4.1, FR-6.2, FR-6.7. Decisions: [ADR 0026](../../decisions/0026-tenant-rails.md), [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md). The owner approved the mockups and the three picks below on 2026-12-28. It is built (`PostgresUse`; `used_by: other_instances` in the services file), and not tried on the homelab yet.

Today only containers on the database's own instance can use it: the role publishes no port, and no setting changes that. A database on a private rail would be of no use to the apps on the protected one, whatever the firewall allows.

## Drawn

| Page | What it shows |
|---|---|
| [`listen-install.html`](../../mockups/console/listen-install.html) | Installing it on a private rail: who uses it |
| [`listen-tab.html`](../../mockups/console/listen-tab.html) | The PostgreSQL tab of one that is there: "Who uses it", with Change |
| [`listen-change.html`](../../mockups/console/listen-change.html) | Changing it, which restarts PostgreSQL |
| [`listen-approve.html`](../../mockups/console/listen-approve.html) | Approving that |
| [`listen-once.html`](../../mockups/console/listen-once.html) | The password shown once (MADE-PASSWORD), with both hosts |

## Who uses it

- **Apps on this instance:** as today. Nothing changes for a database that is there, and its services file stays as it is.
- **Apps on other instances too:** PostgreSQL also listens on the instance's address, port 5432.

It is one new setting of the service, in the services file. An instance that a request makes has no record until a plan of its root has seen it: its port is exposed then, and the rule is there before. At install it is on the dialog and on Request instance's card. Later it is a line of its own on the PostgreSQL tab, not a field in Edit settings, because it opens something and restarts the database.

## One change opens all of it

The change writes the services file and, where there is something to open, the tenant's rules file, as SERVICE-REACH's does: one pull request, one approval, the rules first and then the service. A rule that is early is harmless, since nothing listens yet.

| Where the instance is | What the change opens |
|---|---|
| A private rail, with a protected one in front | 5432 to the protected rail (ADR 0026 section 5) |
| A protected rail, with a public one in front | 5432 to the public rail. The approval says so |
| A public rail, or a tenant with one rail | Nothing. The port is exposed, so other tenants can be allowed to it by a rule, as today |

- **The port is exposed in the same change,** as `postgres`, 5432/tcp. One that is exposed already is used as it is.
- **Instances on the same rail need no rule,** and none can stop them: their traffic never passes OPNsense. The dialog and the approval say so.
- **Back to this instance only:** the rule goes first, then the port. A port that is exposed with others under one name stays: closing it would close those too. Refused while another tenant's rule uses the port, with that rule in the button's place, as Remove is today.
- **Checked again before the merge, and again before anything is opened or closed:** if the rails in front changed since, or another tenant's rule uses the port by then, it stops.
- **Merged, it can only be finished:** main has the setting then, so rejected, the next change of any service would open or close the port. While it isn't done, the tab names it, and the instance's other services changes wait. One that lets others in and can't be finished is ended by taking it back. If that ends unmerged, the first is open again. Changed back on GitHub, a change ends when it is tried again, and says what it leaves open. Its port is then closed on the instance's Overview, also when main's rules file was changed back too: there is nothing to merge, so main is planned and approved as it is. Until then, other instances can't be chosen again: main may have no rule for them.
- **Any other change whose play would open or close the port says so** on its approval, as after an edit by hand: main's setting against the one that was last applied, or against the default where nothing is known of that.
- **PostgreSQL isn't removed** while apps on other instances use it: its tab, where that is taken back, would go.
- **It waits for RAILS-CREATE** for the openings between rails. The rest works in today's tenants.

## What the restart is

Docker can't add a port to a container that exists, so the container is made again on the same data. PostgreSQL is away for some seconds, and its apps' connections end. The dialog and the approval both say it. An install restarts nothing.

## The firewall on the instance

The image's nftables lets in only SSH and what a service declares. **A port that Docker publishes isn't stopped by it.** Docker sends such traffic on to the container (forwarded), and the image filters only what is for the instance itself (input). That is on purpose (`images/roles/harden/templates/nftables.conf.j2`, review R94-2).

- So **publishing is what opens the port on the instance**, with no file in `/etc/nftables.d`. The instance's own firewall is no second gate for it.
- **OPNsense is the only gate** between rails and between tenants. On the rail itself there is none, as for every published port today.
- **It is published for IPv4 only** (`0.0.0.0:5432`), not on one address: the instance's address changes when it moves to another rail, and Docker wouldn't start a container for an address that isn't there. The tenants' networks are IPv4.
- The role refuses, before it changes anything, when something else on the instance has 5432 already.

## Signing in, and TLS

**True today,** from PostgreSQL's image and the role: a connection from outside the container needs a user and its password, checked with scram-sha-256. Only connections from inside the container need none. TLS is off.

- **The app's user** connects as it does from a container today. scram never sends the password, so nobody on the way can read it. The data itself is readable on the way.
- **The superuser may not connect from outside.** Its password is random and stays on the instance, but nothing needs it from there. `pg_hba.conf` gets lines that refuse it, before the first one that lets anyone in from outside, and loses them when it is taken back (`opw-postgres-hba.py`). Any other line for outside must ask for a password by scram-sha-256: over one that doesn't, or that can't be read, the role stops before it publishes the port. PostgreSQL is asked too, before the port is published and once it has read the file (`pg_hba_file_rules`), and the file is put back as it was if it can't read it: it wouldn't start again. A new database runs without its port until its lines are in. Another superuser, made by hand, isn't refused: a list of them would be wrong as soon as one is made (README).
- **No list of addresses in `pg_hba.conf`.** It would be a second list of who may connect, and wrong after each move. OPNsense has the one that counts.
- **TLS:** not now, decision 2.

## Never on the console's own

The console's instance isn't offered it, in the dialog, on the tab or by a request that is posted anyway. The worker never applies the PostgreSQL role there as it is (`Runs::AnsibleWork::KEPT_ON_CONSOLE`).

A legacy tenant's instance isn't offered it either: its network isn't the console's to open or close.

## The hosts an app is given

MADE-PASSWORD's dialog shows each host that works, with a word on from where:

- `db-1.example.net`, port 5432: from other instances. Only when they may use it.
- `postgres`, port 5432: on db-1, from containers on the database's Docker network.

The PostgreSQL tab's Details has the same two.

## Tests

- The compose file has a port only with the setting, also with pgBackRest, whose file goes over the same one. Without it, the file is byte for byte today's.
- `pg_hba.conf`: the superuser is refused from another address, the app's user isn't, and the role's own check, the backups and the console's reads still pass.
- The change opens exactly what the approval lists, for each kind of rail. A posted request for the console's instance is refused.
- A move of its data (MOUNT-MOVE), a restore test and a minor upgrade keep the port, and none of their helper containers has it.

**On the homelab,** as nothing here was tried on a real instance:

1. From the protected rail, the app's user signs in to `db-1.example.net`. From the public rail, and before the change, nothing answers.
2. An instance beside db-1 connects with no rule.
3. `nft list ruleset` on the instance shows the image's table unchanged, and the port still answers after a reload of nftables and after a reboot.
4. How long the restart takes.

## Decided (owner, 2026-12-28)

1. **What is chosen at first?** "Other instances too" on a private rail that has a protected one in front, else "this instance". On a private rail a database is there for the apps in front of it.
2. **TLS between the app and the database?** Not now. The password is never sent, the way there is your own network, and TLS needs a certificate that each app has to trust. It can be added later without changing anything here.
3. **Is the port exposed in a tenant with one rail too?** Yes. It opens nothing by itself, and another tenant can then be allowed to it without a second trip.
