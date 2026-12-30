# PLAUSIBLE-SERVICE: Plausible analytics as a marketplace service

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.1). Decisions: [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md), [ADR 0017](../../decisions/0017-persistent-volumes.md).

The owner's request (2026-12-22): web analytics for their sites on Plausible, self-hosted, installed on an instance like any other service.

## What it is

`ansible/roles/plausible` runs [Plausible Community Edition](https://github.com/plausible/community-edition) as one Docker Compose project, `plausible`: the app, its PostgreSQL (accounts, sites, goals) and its ClickHouse (visits). It follows that release's own `compose.yml`. One install tracks any number of sites.

- **Inputs:** the public hostname, or none (below), and the disk its data is on (VOLUME-ROLES). Nothing else is asked.
- **No new screen.** The marketplace's card, install dialog and tab are drawn from the catalog entry; the `hostname` input type is the one addition (ADR 0009's amendment).
- **Its databases are its own,** not the postgres role's: Plausible migrates them on each upgrade, and the two never share a container, port or volume folder.
- **Data** is under one folder, `/opt/plausible` or `/srv/<volume>/plausible`: `postgres`, `clickhouse`, `app` and `secret_key_base`. As with PostgreSQL, it stays where its install put it; to start over somewhere else, stop it, then delete its folder and `docker-compose/plausible.yml` on the instance.
- **Secret key:** made on the instance at install, readable by the app's user alone, and mounted at `/run/secrets`. It is not a console secret: there is nothing to type, and losing it with the data costs nothing more.
- **Port 8000** is plain HTTP, for Cloudflare Tunnel or another proxy in front. The databases publish no port. Who reaches 8000 is OPNsense's to decide, as for any port (FR-6.7).

## Without a public hostname

With no hostname (owner, 2026-12-30) it is opened only on the owner's own network, such as over a VPN, at `http://<the instance's DNS name>:8000`. Plausible checks the address it's opened at: with `https` in it, signing in over HTTP fails, and at another name its pages don't update. So the role sets one or the other, never both.

Visitors' browsers can't reach it there. The site passes the script and `/api/event` on to it from its own server, with each visitor's address in `X-Plausible-IP`.

Renaming the instance changes the address: check its services afterwards and approve what they show, then change the address wherever the site's own server has it. Adding a hostname later, or taking it away, is an edit of its settings. Taking it away doesn't remove its tunnel route: remove that too, or Plausible stays public there with live pages that don't work.

## Opening it the first time

1. With a hostname, route it to port 8000 on the instance (Cloudflare Tunnel's Routes, `http`).
2. Open it and make the first account **right away**: until then, whoever opens it first can. After that, only people it invites can register.
3. Add each site, and put its script on the site (without a hostname, the site's server passes page views on instead).

If Cloudflare Access is put in front of the hostname, `/js/*` and `/api/event` need a bypass, or no visit is counted.

## Upgrades

A pull request that changes `plausible_version` and the two database images together in `defaults/main.yml`, to what that release's `compose.yml` names, after reading its upgrade notes. Each instance's next check then shows the change, and its apply starts the new release, which migrates its databases. There is no way back from a migration.

## Out of scope

- **Backups.** The backup agent backs up the postgres role's databases only (ADR 0018), so nothing here is backed up. Losing it loses the statistics' history and Plausible's own accounts, site list and goals, which are set up again by hand. ClickHouse would need a method of its own.
- **Email** (invitations and reports), Google integrations and city-level locations: inputs to add when wanted.
- Ubuntu: as for the docker role it needs (`FR-8.7`).
