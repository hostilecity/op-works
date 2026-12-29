# CLOUDFLARE-TUNNEL-SERVICE: Cloudflare Tunnel as a marketplace app, with routes in the console

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.1, FR-4.2, FR-6.8). Decisions: [ADR 0001](../../decisions/0001-git-is-the-source-of-truth.md), [ADR 0003](../../decisions/0003-web-and-worker-split.md), [ADR 0004](../../decisions/0004-generated-terraform-and-vm-module.md), [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md), [ADR 0012](../../decisions/0012-terraform-values-in-git.md); the amendment this issue proposes is in ADR 0003. Mockups: [`services-v3-tunnel-marketplace.html`](../../mockups/console/services-v3-tunnel-marketplace.html), [`services-v3-tunnel-install.html`](../../mockups/console/services-v3-tunnel-install.html), [`services-v3-tunnel.html`](../../mockups/console/services-v3-tunnel.html), [`services-v3-tunnel-route.html`](../../mockups/console/services-v3-tunnel-route.html).

## Scope

Cloudflare Tunnel is a marketplace app installed on a VM, in any tenant. **One install is one tunnel.** Its routes (hostname → VM and port) are configured in the console.

## Decisions (owner, 2026-12-17)

- **Routes live in the console.** Each route is a service input in the tunnel VM's services file in git. Ansible renders cloudflared's local configuration from the routes on main (a locally managed tunnel). The VM holds only the tunnel's credential.
- **Terraform is the pattern.** The tunnel and each route's DNS record are Cloudflare resources in Terraform, written by the console as generated files in the VM's tenant root (ADR 0004), like each VM's own DNS record in `modules/vm`, and changed only through the normal change flow: pull request, plan, approval, apply.
- **The system creates the tunnel,** through Terraform; nobody creates it by hand or sees its credential.
- **Access rules don't change with the tunnel.** A route never creates, changes or removes an inbound rule or an exposure; access is managed on the Access tabs exactly as for any other VM.
- **Package source: Cloudflare's apt repository,** `pkg.cloudflare.com`, with its signing key pinned in the role and a pinned version.
- **Naming:** on the VM, the app's tab is labelled **Tunnel**; the marketplace card is **Cloudflare Tunnel**.

## Terraform

- **`tf-config/modules/cloudflare_tunnel`** (hand-written and reviewed, like `modules/vm`): inputs `account_id`, `name`, `dns_zone` and `routes` (the hostnames only: Terraform holds only the Cloudflare side). It declares:
  - `random_bytes.secret` (32 bytes, `hashicorp/random`): the tunnel secret;
  - `cloudflare_zero_trust_tunnel_cloudflared.this`: `config_src = "local"`, `secret` from the bytes above;
  - `data.cloudflare_zone.this` by name, as `modules/vm` looks its zone up;
  - `cloudflare_record.route[<hostname>]`: a proxied `CNAME` to `<tunnel id>.cfargotunnel.com`, one per route, keyed by hostname;
  - output `tunnel_id`, and output `credential` (`sensitive = true`): the credentials JSON (account tag, tunnel ID, tunnel secret).
- **The generated file** `tf-config/tenants/<tenant>/instance_<vm>.tunnel.tf` (an `instance_*` file, so within what ADR 0004 lets the console write) calls the module with the routes' hostnames from the services file, the account ID, and a root output `tunnel_<vm>_credential` (`sensitive = true`). The account ID isn't secret; the Cloudflare integration's check records it from the zones the token reaches.
- **The token** is the root's existing Cloudflare credential: the Cloudflare integration's token that the worker already passes as `TF_VAR_cloudflare_api_token` (ADR 0012). It already has Zone › Zone › Read and Zone › DNS › Edit on its zones (VM-DNS-ZONE); it gains **Account › Cloudflare Tunnel › Edit** on the one account (ADR 0003's amendment). The integration's check proves it. One Cloudflare token for every root, with the union of what the console's Cloudflare features need: Zone › Zone › Read and Zone › DNS › Edit on its zones (VM-DNS-ZONE), Account › Cloudflare Tunnel › Edit (CLOUDFLARE-TUNNEL-SERVICE, ADR 0003's amendment), and Account › Access: Apps and Policies › Edit and Account › Access: Identity Providers › Read (CLOUDFLARE-ACCESS-SERVICE, ADR 0025).
- **The provider lock file.** The module adds `hashicorp/random`; the install change's plan records it in the root's `.terraform.lock.hcl`, committed in the same change (ADR 0012).

## The app

`ansible/roles/cloudflare_tunnel`, catalog entry `meta/console.yml` (ADR 0009):

- **Catalog fields:**
  - `name: cloudflare_tunnel`, title "Cloudflare Tunnel" (the marketplace card), category `networking`, icon `tunnel`;
  - `installed_by: ansible`, `depends_on: []`;
  - `ports: []`, since its metrics listen on `127.0.0.1` only.
- **Inputs:**
  - `tunnel_name`;
  - `routes`, a list of `{ hostname, vm, port, scheme }`. `vm` is a VM's name and `port` a port number. `scheme` is `https` (the default, which verifies the origin's certificate) or `http`.
- One install per VM.

### Install

- **One change** writes the services file (the app, no routes) and `instance_<vm>.tunnel.tf` (the tunnel, no records). Its apply runs Terraform (the tunnel is created), then Ansible (the app is installed with the credential, below).
- **Outbound.** The install dialog lists the outbound access the VM's tenant lacks and adds it in the same change (since SERVICE-REACH, [its spec](service-reach.md); before that, on the tenant's Access tab). It needs:
  - Cloudflare, 7844 tcp and udp: the tunnel's connections;
  - Cloudflare, 443/tcp: its API;
  - the Debian mirrors;
  - `pkg.cloudflare.com`, 443/tcp: the apt repository.
- **Package.** The role adds Cloudflare's apt repository with its signing key pinned in the role (a `signed-by` keyring the role writes, never fetched at run time) and installs `cloudflared` at the version pinned in the role's defaults, held so unattended-upgrades doesn't move it. A version bump is a reviewed pull request. cloudflared's own updater is off (`no-autoupdate: true`).
- **User and unit.** A `cloudflared` system user with no shell. The role writes its own systemd unit:
  - `User=cloudflared`;
  - `ExecStart=/usr/bin/cloudflared --no-autoupdate --config /etc/cloudflared/config.yml --metrics 127.0.0.1:20241 tunnel run`;
  - `LoadCredential=tunnel.json:/etc/cloudflared/credentials.json`;
  - `NoNewPrivileges=yes`, `ProtectSystem=strict`, `ProtectHome=yes`, `PrivateTmp=yes`, an empty `CapabilityBoundingSet=`;
  - `Restart=on-failure`.
- **Configuration.** `/etc/cloudflared/config.yml`, 0640 `root:cloudflared`, rendered from the routes on main:
  - `tunnel:` the tunnel ID (not a secret, read from the root's `tunnel_id` output);
  - one ingress rule per route, sorted by hostname, with `service: <scheme>://<vm>-vm.<zone>:<port>`;
  - `originServerName: <hostname>` for HTTPS;
  - a final `http_status:404`;
  - `credentials-file` set to the systemd credential's path.
  - A change restarts the service.
- **Remove** (refused while routes exist) is one change: Ansible stops and disables cloudflared, then Terraform destroys the tunnel (the generated file goes).
- The VM's CIS-aligned hardening is the image's; the role adds nothing that weakens it.

### Secrets

The tunnel credential is the credentials JSON: account tag, tunnel ID and tunnel secret.

- **It lives in Terraform state.** The secret is generated by Terraform (`random_bytes`) and kept, like every value of the root, in its state in the state bucket. State is never committed, and state and plan JSON are never logged (the existing rule, ADR 0012).
- **Where it never appears:** git, the services file, a pull request, the run log, Activity, a page, or a command line.
- **How it reaches the VM**, as other secrets reach plays:
  - for each Ansible run that applies the instance's services, the worker reads the root's sensitive output (`terraform init`, then `terraform output -raw tunnel_<vm>_credential`, with the state bucket's key alone), captured in memory and masked in the log before anything else is written; it isn't stored in the console's database. A check leaves the credential already there as it is, and nothing reads it back (as built, #324; every apply since TUNNEL-REBUILD);
  - it passes it to Ansible only in the environment;
  - every task that touches it is `no_log: true` and `diff: false`;
  - the role writes it with `ansible.builtin.copy` `content:` to `/etc/cloudflared/credentials.json`, 0600 `root:root`;
  - systemd hands it to the service.
- **Logs.** Logs shown on the Tunnel tab are redacted on the worker (query strings, authorization and cookie values, token-shaped strings) and are never written to `run_log_lines`.

### The Tunnel tab (`tunnel_read`)

The tab's status needs a read from the VM, so `tunnel_read` stays: a read-only worker run over SSH, every 5 minutes and from Refresh:

- cloudflared's metrics and `/ready` on `127.0.0.1:20241`: connections registered, version, requests and origin errors in the last hour;
- the unit's state and uptime;
- the journal's last lines, redacted.

Each route's DNS state comes from Terraform, not from a read of Cloudflare: **In place** when the root's last plan shows its record with no change; **Pending** while the route's change isn't applied; **Drifted** when the root's drift plan shows the record changed in Cloudflare (the next apply puts it back).

Layout: tiles for connections, routes, requests and version; cards for Routes (Add route; Edit and Remove per row), Log, Tunnel (with where it is defined, and the credential as a read-only fact), Recent runs and About; Remove is off while routes exist.

### Routes

Each add, edit or remove of a route is **one change** to two generated files in the tenant root: the services file (the route) and `instance_<vm>.tunnel.tf` (its record). The change's plan runs Terraform's plan and Ansible's check; it is approved with a second factor like any change; its apply runs Terraform, then Ansible.

1. **Add:** Terraform creates the record; Ansible renders the configuration with the new route.
2. **Remove:** Terraform destroys the record; Ansible renders the configuration without it.
3. **Edit** (target or scheme): the services file only; Terraform has nothing to change. To change a hostname, add a new route and remove the old one.

**An existing record is refused,** but for one that points to another tunnel, which the route takes over ([TUNNEL-ROUTE-TAKEOVER](tunnel-route-takeover.md), 2026-12-23, awaiting the owner). Before planning, the change's plan run looks each new hostname up in Cloudflare with the root's token. A record that isn't in this root's state refuses the change: "<hostname> already has a DNS record that doesn't point at this tunnel. Remove it in Cloudflare first." If one appears between plan and apply, Cloudflare refuses the duplicate and the apply fails. Nothing is imported and nothing is overwritten.

Add route also refuses:
- a hostname another route has (it opens that route's Edit);
- a zone the token can't edit.

## Failure

- **A step fails part-way:** the change stops there and says which step. Retry resumes from that step; Revert opens the inverse change. A record without configuration serves a 404 from cloudflared.
- **cloudflared is down or misconfigured:** the connections tile drops, and the hostnames fail at Cloudflare. Reverting the last route change restores the previous configuration.
- **The token lacks a permission:** the plan or apply fails and names it. Nothing changes in Cloudflare.

## Out of scope (later)

- Cloudflare Access policies for the hostnames.
- Load balancing, several connector replicas, several tunnels on one VM.
- Private network routing, TCP or SSH routes, wildcard hostnames.

## As built (#324)

Readings the build chose where the spec left a choice, each the simplest:

- **Any zone of the token (TUNNEL-ZONES; owner, 2026-12-29).** `dns_zone` is the zone of the tunnel instance's own record. Add route's Zone offers it first, then every other zone the Cloudflare token can edit.
  - **The record** of a route in another zone is a resource of the root's own in the tunnel's file ([ADR 0004](../../decisions/0004-generated-terraform-and-vm-module.md)). Such a route's zone is kept with the change (`zones`).
  - **One zone in another,** as staging.example.net in example.net: a new hostname goes in the longest zone it ends with, and a zone's own name is no route. A route from before stays where it is.
  - **Only the tunnel's own zone** is offered while the last check couldn't tell that the zones are in the tunnel's account: Cloudflare serves no other account's hostname through it.
  - **A zone the token lost:** the route can be edited. Removed, its record stays in Cloudflare, and the page says so. No route is added meanwhile, and no other removed, as Terraform couldn't read the record that is there: Add and Remove say so. With two such routes, neither can be removed until the token has one of the zones again.
  - **After a rollback** to a release before this, the console plans and applies as before, and refuses to write the tunnel's file while such a route is there.
- **The tunnel's ID** goes in cloudflared's configuration from the credential the run is given (its `TunnelID`, read in a `no_log` task), or else from the `tunnel:` line of the configuration already on the instance; the credential on the instance is never read back. One sensitive output, `tunnel_<vm>_credential`, and no second one. The Tunnel card shows the ID from the instance's read.
- **The credential reaches Ansible in every apply** of the instance's services: a change of the tunnel, any other services change, Check and approve, and the install after a rebuild ([TUNNEL-REBUILD](tunnel-rebuild.md); before it, only a change that writes the tunnel file). A check never gets it and leaves the one on the instance as it is; a check of an instance without one skips the configuration and the service.
- **The signing key** is `ansible/roles/cloudflare_tunnel/files/cloudflare-main.gpg`, added in a reviewed pull request (the role's defaults say how, and name its fingerprint); the role refuses to run without it.
- **The lock file.** The install's propose run records hashicorp/random in the root's `.terraform.lock.hcl` with `terraform init -backend=false` before its commit; a new tenant's generated lock file keeps its header.
- **DNS states** come from the root's plans: each plan of the root records each route record's state for the Tunnel tab; a record main still has to create or delete is Pending.
- **The plan guard.** A tunnel change's plan may change only the tunnel's module. Outside a Remove, it never deletes or replaces the tunnel or its secret: only the install creates them, and a route change only creates, updates (a drifted record put back) or deletes its records. A Remove only deletes.
- **The token's tunnel permission is optional in the Cloudflare check:** a token without it still passes (instances' DNS zones keep working), the check shows it as not available, and only Cloudflare Tunnel is refused.
- **The install dialog's outbound rows** (replaced by SERVICE-REACH's list) were In place when the tenant's outbound rules on main name the OPNsense alias `Cloudflare` (7844 TCP and UDP, 443 TCP), `debian` (80 and 443 TCP) or `pkg_cloudflare_com` (443 TCP) with those ports, or, for 80 and 443, when its posture has HTTP and HTTPS out built in. A legacy tenant's are Not known.
- **Retire, Move and Edit settings (owner, 2026-12-17).** Retire of an instance with Cloudflare Tunnel removes it in the same change: the retire deletes `instance_<vm>.tunnel.tf` with the instance file, so its apply destroys the tunnel and its routes' DNS records with the VM. The retire's plan may only delete the tunnel's module, and only when the change deletes its file. cloudflared isn't stopped first: the VM is destroyed in the same apply (a stop would be best-effort at most). Move stays refused while the tunnel is installed: remove Cloudflare Tunnel first. Edit settings stays refused.
