# CLOUDFLARE-TUNNEL-SERVICE: Cloudflare tunnel as a marketplace app, with routes in the console

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.1, FR-4.2, FR-6.3, FR-6.8). Decisions: [ADR 0001](../../decisions/0001-git-is-the-source-of-truth.md), [ADR 0003](../../decisions/0003-web-and-worker-split.md), [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md), [ADR 0024](../../decisions/0024-tenant-postures-explicit-egress.md); the amendments this issue proposes are in ADRs 0003 and 0009. Rules model: [ACCESS-PORTS](access-ports.md). Mockups: [`services-v3-tunnel-marketplace.html`](../../mockups/console/services-v3-tunnel-marketplace.html), [`services-v3-tunnel-install.html`](../../mockups/console/services-v3-tunnel-install.html), [`services-v3-tunnel.html`](../../mockups/console/services-v3-tunnel.html), [`services-v3-tunnel-route.html`](../../mockups/console/services-v3-tunnel-route.html), [`access-v4-tenant-tunnel.html`](../../mockups/console/access-v4-tenant-tunnel.html), [`access-v4-vm-tunnel.html`](../../mockups/console/access-v4-vm-tunnel.html).

## Scope

A Cloudflare tunnel is a marketplace app installed on a VM, in any tenant. **One install is one tunnel.** Its routes (hostname → VM · exposed port) are configured in the console.

## Decisions (owner, 2026-12-17)

- **Routes live in the console.** Each route is a service input in the tunnel VM's services file in git. Ansible renders cloudflared's local configuration from the routes on main (a locally managed tunnel). The VM holds only the tunnel's credential.
- **DNS by the worker.** The worker creates and removes each route's DNS record, a proxied `CNAME` to `<tunnel id>.cfargotunnel.com`, with a scoped Cloudflare token only the worker can open (ADR 0003's amendment).
- **A route opens the matching inbound rule.** Each route adds its VM port as a target of the rule whose source is the tunnel VM's tenant, in the target's tenant (ACCESS-PORTS: one rule per source, 1:1 targets). A target in the tunnel VM's own tenant needs no rule.

- **The worker creates the tunnel** (owner, 2026-12-17) through Cloudflare's API (`config_src: local`, with a secret it generates), and seals the credential to itself. Nobody sees the credential, and Remove deletes the tunnel.
- **The token's scope** (owner, 2026-12-17): Zone › DNS › Edit and Zone › Zone › Read on the zones routes may use, and Account › Cloudflare Tunnel › Edit on the one account.
- **Package source: Cloudflare's apt repository** (owner, 2026-12-17), `pkg.cloudflare.com`, with its signing key pinned in the role and a pinned version.

## The app

`ansible/roles/cloudflare_tunnel`, catalog entry `meta/console.yml` (ADR 0009):

- **Catalog fields:**
  - `name: cloudflare_tunnel`, title "Cloudflare tunnel", category `networking`, icon `tunnel`;
  - `installed_by: ansible`, `depends_on: []`;
  - `ports: []`, since its metrics listen on `127.0.0.1` only.
- **Inputs:**
  - `tunnel_name`;
  - `routes`, a list of `{ hostname, vm, port, scheme }`. `port` is the name of one of `vm`'s exposures. `scheme` is `https` (the default, which verifies the origin's certificate) or `http`.
- One install per VM.

### Install

- **Outbound.** The install dialog lists the outbound access the VM's tenant needs and whether each rule exists. They are added on the tenant's Access tab like any outbound rule:
  - Cloudflare, 7844 tcp and udp: the tunnel's connections;
  - Cloudflare, 443/tcp: its API;
  - the Debian mirrors;
  - `pkg.cloudflare.com`, 443/tcp: the apt repository.
- **Package.** The role adds Cloudflare's apt repository with its signing key pinned in the role (a `signed-by` keyring the role writes, never fetched at run time) and installs `cloudflared` at the version pinned in the role's defaults, held so unattended-upgrades doesn't move it. A version bump is a reviewed pull request. cloudflared's own updater is off (`no-autoupdate: true`).
- **The tunnel.** The install change's apply runs `tunnel_create` before Ansible; the tunnel ID (not a secret) is recorded in the services file, as the fleet host ID is stored by FLEET-AGENT-SERVICE.
- **User and unit.** A `cloudflared` system user with no shell. The role writes its own systemd unit:
  - `User=cloudflared`;
  - `ExecStart=/usr/bin/cloudflared --no-autoupdate --config /etc/cloudflared/config.yml --metrics 127.0.0.1:20241 tunnel run`;
  - `LoadCredential=tunnel.json:/etc/cloudflared/credentials.json`;
  - `NoNewPrivileges=yes`, `ProtectSystem=strict`, `ProtectHome=yes`, `PrivateTmp=yes`, an empty `CapabilityBoundingSet=`;
  - `Restart=on-failure`.
- **Configuration.** `/etc/cloudflared/config.yml`, 0640 `root:cloudflared`, rendered from the routes on main:
  - one ingress rule per route, sorted by hostname, with `service: <scheme>://<vm>-vm.<zone>:<port>`;
  - `originServerName: <hostname>` for HTTPS;
  - a final `http_status:404`;
  - `credentials-file` set to the systemd credential's path.
  - A change restarts the service.
- The VM's CIS-aligned hardening is the image's; the role adds nothing that weakens it.

### Secrets

The tunnel credential is the credentials JSON: account tag, tunnel ID and tunnel secret. It is handled like the fleet agent's enrollment token:

- **Where it never appears:** git, the services file, a pull request, the run log, Activity, a page after saving, or a command line.
- **How it is sealed:** the worker generates the secret, creates the tunnel and seals the credential to itself (`CredentialBox`). Nobody, the web app included, can read it.
- **How it reaches the VM:**
  - the worker passes it to Ansible only in the environment, masked in the log first;
  - every task that touches it is `no_log: true`;
  - the role writes it with `ansible.builtin.copy` `content:` to `/etc/cloudflared/credentials.json`, 0600 `root:root`;
  - systemd hands it to the service.
- **Logs.** Logs shown on the tab are redacted on the worker (query strings, authorization and cookie values, token-shaped strings) and are never written to `run_log_lines`.

### The tab (`tunnel_read`)

A read-only worker run, every 5 minutes and from Refresh:

- **From the VM:**
  - cloudflared's metrics and `/ready` on `127.0.0.1:20241`: connections registered, version, requests and origin errors in the last hour;
  - the unit's state and uptime;
  - the journal's last lines, redacted.
- **From Cloudflare,** each route's record:
  - **In place:** this tunnel's proxied CNAME;
  - **Pending:** the route's change isn't applied yet;
  - **Not this tunnel's:** the record was changed or removed in Cloudflare after the route was applied. The row says to fix it there or remove the route.
- **Layout:**
  - tiles for connections, routes, requests and version;
  - cards for Routes (Add route; Edit and Remove per row), Log, Tunnel (with the credential as a read-only fact), Recent runs and About;
  - Remove is off while routes exist.

### Routes

Each add, edit or remove of a route is **one change**: the services file and the target tenant's access file together (ADR 0009's amendment), approved with a second factor like any change. It applies in this order:

1. **Add:** the rule, then cloudflared's configuration (`service_apply`), then DNS (`tunnel_dns apply` creates the proxied CNAME, with comment `op-works tunnel <tunnel id>`).
2. **Remove:** DNS first (`tunnel_dns remove` deletes the record only while it is this tunnel's), then the configuration, then the rule.
3. **Edit** (target or scheme): the rule adds the new target, then the configuration, then the rule drops the old target. DNS doesn't change. To change a hostname, add a new route and remove the old one.

**An existing record is refused.** If the hostname already has a DNS record that isn't this tunnel's, Add route is refused: "<hostname> already has a DNS record that doesn't point at this tunnel. Remove it in Cloudflare first." The dialog checks this when you add the route, and `tunnel_dns apply` checks again and fails, changing nothing, if a record appeared in between. Nothing ever overwrites a record.

Add route also refuses:
- a hostname another route has (it opens that route's Edit);
- a zone the token can't edit;
- a VM with no exposed port;
- a VM whose tenant's posture doesn't take the tunnel VM's tenant (ADR 0024).

Removing a port a route uses, or unticking it in the rule's Edit, is refused, and the refusal names the route.

## Failure

- **A step fails part-way:** the change stops there and says which step. Retry resumes from that step; Revert opens the inverse change. A rule without configuration, or configuration without DNS, serves nothing new.
- **cloudflared is down or misconfigured:** the connections tile drops, and the hostnames fail at Cloudflare. Reverting the last route change restores the previous configuration.
- **The token lacks a permission:** `tunnel_dns` fails and names the permission. No record changes.

## Out of scope (later)

- Cloudflare Access policies for the hostnames.
- Load balancing, several connector replicas, several tunnels on one VM.
- Private network routing, TCP or SSH routes, wildcard hostnames.
