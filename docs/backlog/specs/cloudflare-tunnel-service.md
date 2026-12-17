# CLOUDFLARE-TUNNEL-SERVICE: Cloudflare tunnel (cloudflared) as a marketplace service, with routes in the console

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.1, FR-4.2, FR-6.3, FR-6.8). Decisions: [ADR 0001](../../decisions/0001-git-is-the-source-of-truth.md), [ADR 0003](../../decisions/0003-web-and-worker-split.md), [ADR 0008](../../decisions/0008-agent-enrollment-through-fleet-cmdb.md), [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md), [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md), [ADR 0024](../../decisions/0024-tenant-postures-explicit-egress.md); the amendments this issue proposes are marked in ADRs 0003, 0009 and 0024. Model for rules: [ACCESS-PORTS](access-ports.md). Mockups: [`services-v3-tunnel-marketplace.html`](../../mockups/console/services-v3-tunnel-marketplace.html), [`services-v3-tunnel-install.html`](../../mockups/console/services-v3-tunnel-install.html), [`services-v3-tunnel.html`](../../mockups/console/services-v3-tunnel.html), [`services-v3-tunnel-route.html`](../../mockups/console/services-v3-tunnel-route.html), [`services-v3-tunnel-move.html`](../../mockups/console/services-v3-tunnel-move.html), [`access-v4-tenant-tunnel.html`](../../mockups/console/access-v4-tenant-tunnel.html), [`access-v4-vm-tunnel.html`](../../mockups/console/access-v4-vm-tunnel.html), [`access-v4-tenant-edge.html`](../../mockups/console/access-v4-tenant-edge.html), [`tenant-new-edge.html`](../../mockups/console/tenant-new-edge.html).

## Why (owner, 2026-12-17)

The tunnel runs on the legacy `lb` VM on the protected /24. It reaches every tenant through OPNsense's hand-made "allow PROTECTED net to any" rule, so production answered through the tunnel even though the console had only granted lb staging. OPNsense filters traffic where it enters, so lb's flows are decided on the protected /24's interface, where the hand-made rule passes everything; the console's rule for staging was never what let lb in, and leaving production out of it changed nothing.

The fix is a tunnel the console runs, in a tenant whose only flows are explicit: a new protected tenant `edge`, one VM (`cloudflared`), the **Cloudflare tunnel** service from the marketplace, and routes added one hostname at a time, each opening exactly the inbound rule it needs. Then lb is emptied and retired.

## Decisions (owner, 2026-12-17)

- **Routes live in the console.** Each route (hostname → VM · exposed port, and the origin's scheme) is a service input in the edge VM's services file in git. Ansible renders cloudflared's local configuration from it (a **locally managed** tunnel). The VM holds only the tunnel's credential.
- **DNS by the worker.** The worker creates and removes each hostname's record, a proxied `CNAME` to `<tunnel id>.cfargotunnel.com`, with a scoped Cloudflare API token that only the worker can open. The web app still holds no provider credential (ADR 0003, amendment).
- **The edge tenant is protected, not public** (ADR 0024 section 5, amendment). cloudflared only dials out; protected has no implicit egress, so its outbound is listed rule by rule; and private tenants take grants from protected ones only, so a private VM can still be a target.
- **Each route opens the matching inbound rule.** The target's tenant gets one rule with source tenant `edge` (ACCESS-PORTS: one rule per source, 1:1 targets), and each route adds its VM port as a target. The tunnel reaches only what it serves.
- **Switch-over is per hostname and reversible.** A record that points at another tunnel is never overwritten by an apply; **Move here** moves it with a fresh second factor, and **Move back** restores what it replaced.

## Open for the owner

1. **Who creates the tunnel.** (a) The worker creates it (`POST /accounts/{account}/cfd_tunnel`, `config_src: local`, a secret it generates), builds the credential, seals it to itself and never shows it; Remove deletes the tunnel. The token then also needs **Account › Cloudflare Tunnel › Edit**. (b) The owner runs `cloudflared tunnel create edge` and pastes the credentials file's one line as a secret field (a service secret, `CLOUDFLARE_TUNNEL_EDGE`) and the tunnel ID; the token needs only DNS. Recommended: **(a)**, so the credential never passes through a person or a clipboard, at the cost of one more permission.
2. **The token.** A new integration, **Cloudflare tunnel**, with **Zone › DNS › Edit** on the zones routes may use (and Zone › Zone › Read, to find them), plus Account › Cloudflare Tunnel › Edit under (a). Alternative: reuse the Terraform integration's token, which already has DNS Edit and Zone Read on those zones; then (a) would widen the token Terraform uses. Recommended: the separate token.
3. **The egress alias.** The rules use the existing OPNsense alias **Cloudflare** (the owner's, already used on 443). It must hold Cloudflare's published ranges, which include the tunnel edges (`198.41.192.0/24`, `198.41.200.0/24`, within `198.41.128.0/17`); the owner confirms, or makes a narrower `cloudflare_tunnel` alias for 7844.
4. **Where the package comes from.** The role installs a pinned `.deb` from GitHub's releases with its SHA-256 pinned in the role (needs an alias for GitHub's release download hosts at install). Alternative: Cloudflare's apt repository with its pinned signing key and a version pin (needs `pkg.cloudflare.com`).
5. **One change for a route.** A route change writes the edge VM's services file and the target tenant's access file, and applies the rule before Ansible and DNS. ADR 0009's amendment proposes this; the other way is two linked changes.
6. **Move back keeps a record outside git.** The record Move here replaced is kept in the console's database until the route is removed. ADR 0003's amendment proposes this as a DNS change outside an apply, like the PostgreSQL upgrade's Ansible apply; the alternative is rolling back by hand in Cloudflare.
7. **Targets on legacy /24s.** Legacy VMs take no new rules (ACCESS-PORTS), so a hostname served by a VM still on a legacy /24 moves after that VM moves into a tenant.

## The service

`ansible/roles/cloudflare_tunnel`, catalog entry (`meta/console.yml`, ADR 0009):

- `name: cloudflare_tunnel`, title "Cloudflare tunnel", category `networking`, icon `tunnel`, `installed_by: ansible`, `depends_on: []`, `ports: []` (it listens on nothing but its metrics on `127.0.0.1`).
- Inputs: `tunnel_name` (a DNS-style label); under (b) `tunnel_id` (a UUID) and `credential` (`type: secret`, the service secret's name); `routes`, a list of `{ hostname, vm, port, scheme }` where `port` is an exposure's name on `vm` and `scheme` is `https` (the default; the origin's certificate is verified, Cloudflare's Origin CA included) or `http`. No "no TLS verify" option.
- Offered only on a VM in a non-legacy tenant (a legacy /24's VM would again sit behind its hand-made rules), one per VM. The edge tenant holds only tunnel VMs, since a rule's source is the whole tenant.
- The services file holds the routes and the tunnel ID (both non-secret). Under (a) the tunnel ID is written to the services file by the install change's apply, as the fleet host ID is stored by FLEET-AGENT-SERVICE.

### Install

- **Package:** the role downloads the pinned release (`cloudflare_tunnel_version`, `cloudflare_tunnel_sha256` in the role's defaults; a version bump is a reviewed pull request) and checks its SHA-256 before installing it. Never `latest`, and cloudflared's own updater is off (`no-autoupdate: true`).
- **User and unit:** a `cloudflared` system user with no shell and no home; the role's own systemd unit (not `cloudflared service install`): `User=cloudflared`, `ExecStart=/usr/bin/cloudflared --no-autoupdate --config /etc/cloudflared/config.yml --metrics 127.0.0.1:20241 tunnel run`, `LoadCredential=tunnel.json:/etc/cloudflared/credentials.json`, `NoNewPrivileges=yes`, `ProtectSystem=strict`, `ProtectHome=yes`, `PrivateTmp=yes`, `CapabilityBoundingSet=` (empty), `Restart=on-failure`. The configuration's `credentials-file` is the systemd credential's path (`/run/credentials/cloudflared.service/tunnel.json`).
- **Configuration:** `/etc/cloudflared/config.yml`, 0640 `root:cloudflared`, rendered from the routes on main: one ingress rule per route, sorted by hostname, `service: <scheme>://<vm>-vm.<zone>:<port>` (the VM's DNS name, as rules address VMs, FR-6.4), `originServerName: <hostname>` for HTTPS, and a last catch-all `http_status:404`. A change reloads the service (cloudflared re-reads its ingress on restart; the role restarts it, which drops and re-opens connections in seconds).
- **CIS-aligned** hardening of the VM is the image's; the role adds nothing that weakens it.

### Secrets

The tunnel credential (the credentials JSON: account tag, tunnel ID, tunnel secret) is handled as the fleet agent's enrollment token is (FLEET-AGENT-SERVICE):

- Never in git, the services file (it names the secret only), a pull request, the run log, Activity, a page after saving, or a command line.
- (a) The worker generates the tunnel secret, creates the tunnel, and seals the credential to itself (`CredentialBox`, like a service secret). (b) The pasted value is sealed to the worker as it is typed (`ServiceSecret.put!`); the web app can't read it back.
- The worker passes it to Ansible only in the environment, masked in the log first (`RunLog::Masker`). Tasks that touch it are `no_log: true`. The role writes it to `/etc/cloudflared/credentials.json`, 0600 `root:root`, through `ansible.builtin.copy` with `content:` (no shell, no argument), and systemd hands it to the service.
- The worker checks the credential at the change's check, before approval: under (b), that its tunnel ID matches the input, and that the tunnel's configuration source is local (`GET .../cfd_tunnel/{id}` with the token, or by the credential's own read); a dashboard-managed tunnel is refused, since its routes would win.
- Logs shown on the tab are redacted on the worker (best effort: query strings, `Authorization` and cookie values, anything shaped like a token) and are never written to `run_log_lines`, as SERVICE-TABS-DOCKER does.

### The tab (`tunnel_read`)

A worker run over SSH, every 5 minutes and from Refresh, read-only:

- From the VM: `curl -s http://127.0.0.1:20241/metrics` and `/ready` (connections registered, `cloudflared_tunnel_ha_connections`; version, `build_info`; requests and origin errors over the last hour from `cloudflared_tunnel_total_requests` and `cloudflared_tunnel_request_errors`), the unit's state and uptime, and the journal's last lines (locations from "Registered tunnel connection", redacted as above).
- From Cloudflare, with the token: each route's record (`GET /zones/{zone}/dns_records?name=<hostname>`), classified as **In place** (a proxied CNAME to this tunnel), **Points elsewhere** (a CNAME to another `cfargotunnel.com`, with Move here), **Not a tunnel's** (any other record; no Move here), **Missing** (no record; the next apply creates it) or **Pending** (the route's change isn't applied).
- Tiles: connections (n of 4), routes by state, requests and errors last hour, version. Cards: Routes (Add route; Edit and Remove per row), Log, Tunnel (name, ID, who created it, where routes come from, zone, user and unit, the credential as a read-only fact), Recent runs, About (Remove, off while routes exist).

### Routes and the DNS flow

Each add, edit or remove of a route is one change (decision 5): the edge VM's services file, and the target tenant's `access_tenant_<name>.tf` (edge's rule gains or loses the target). The change's check runs the network project's plan and Ansible's `--check --diff`. Approved with a second factor as any change, it applies in order:

1. **Add:** the rule (network apply) → cloudflared's configuration (`service_apply`) → DNS (`tunnel_dns`, mode `apply`): the worker reads the record; none → creates the proxied CNAME with comment `op-works tunnel <tunnel id>`; already this tunnel's → nothing; anything else → leaves it, and the row shows Points elsewhere or Not a tunnel's. An apply never overwrites a record.
2. **Remove:** DNS first (the worker deletes the record only if it is this tunnel's CNAME with its comment; a record pointing elsewhere is left) → configuration → the rule.
3. **Edit** (target or scheme): rule (adds the new target) → configuration → rule (removes the old target, if no other route uses it). DNS doesn't change.

Refusals in the dialog: a hostname another route has (opens its Edit); a `*-vm.<zone>` name, which Terraform keeps for a VM's own record; a zone the token can't edit; a hostname whose record isn't a tunnel's (fix it in Cloudflare by hand); a VM on a legacy /24; a VM in a tenant whose posture doesn't take edge; a VM with no exposed port. Elsewhere: removing an exposed port a route uses is refused naming the route, and so is unticking that target in edge's rule (ACCESS-PORTS' refusal, naming the route).

**Move here** (`tunnel_dns`, mode `move`, fresh second factor, purpose `move_tunnel_record`): only for a route on main and applied, whose record is a CNAME to another `cfargotunnel.com`. The worker re-reads the record, refuses if it changed since the read the operator saw, keeps its content, type, proxied flag, TTL and comment in `tunnel_record_moves`, then updates it to this tunnel with this tunnel's comment. Audited with the old and new targets (record targets aren't secrets).

**Move back** (mode `move_back`, fresh second factor, purpose `move_tunnel_record`): while a kept record exists for that route, re-reads the record, refuses if it isn't this tunnel's CNAME any more, and restores the kept one. The route stays, now Points elsewhere. Removing the route deletes the kept record (a later Move back has nothing to restore).

## Failure and rollback

- **A step fails mid-change:** the change stops at that step and says which; nothing later runs. A rule applied without its configuration is harmless (a pass rule nobody uses); configuration without DNS means the hostname isn't served here yet. Retry resumes from the failed step; Revert opens the inverse change.
- **cloudflared down or a bad configuration:** the tab's connections tile goes to 0 of 4 and the hostnames on it fail at Cloudflare (error 1033). Rollback per hostname is Move back, in seconds, while the old tunnel still runs; that is why lb is retired last. The previous configuration is restored by reverting the route change.
- **Token missing or lacking a permission:** `tunnel_dns` fails, saying which permission (the integration's check proves DNS Edit per zone, and Tunnel Edit under (a)), and no record changes.
- **Record changed by hand in Cloudflare:** the next read shows it; the worker never "corrects" it.

## Migration off lb (runbook)

1. **Create tenant `edge`, protected** (TENANT-CREATE), and add its outbound rules on its Access tab: Cloudflare 7844 tcp and udp, Cloudflare 443/tcp, debian 80 and 443, and the release download host (decision 4). Apply.
2. **Request VM `cloudflared`** in edge: 1 vCPU, 1 GB, 20 GB, Debian 13. No fleet agent unless its egress is added too.
3. **Install Cloudflare tunnel** on it (decision 1). Apply; the tab shows 4 of 4 connections and no routes.
4. **For each hostname, starting with a low-risk one** (staging): check the target VM is in a tenant (not a legacy /24) and exposes the port; **Add route**; approve and apply. The row shows Points elsewhere (the record is lb's tunnel's). Test the origin through the new tunnel without moving DNS if needed (`curl --resolve` against the VM from edge, or a temporary second hostname). Then **Move here**, and check the site. If anything is wrong, **Move back**.
5. **Leave each moved hostname a day** with both tunnels running; lb's ingress for it is now unused.
6. **The console's own hostname last.** Its route makes the console reachable only through a tunnel the console manages; keep LAN/VPN access to its origin ready before moving it.
7. **When every hostname is on edge:** in Cloudflare's dashboard (or `cloudflared tunnel delete` on lb), delete the old tunnel by hand. Check first that no record still points at it (the tab lists none as Points elsewhere). If the dashboard offers to delete DNS records with its public hostnames, decline: those records now point at edge.
8. **Remove lb's inbound rules** in each target tenant (one change per tenant, from its Access tab), then stop cloudflared on lb and retire it (OPS-RUNNER-VM first moves the runner off it). The hand-made "allow PROTECTED net to any" rule in OPNsense is the owner's to remove once nothing on the protected /24 needs it (FR-6.6).

## ADRs to amend (proposed, for the owner)

- **ADR 0003:** the Cloudflare tunnel integration (scope as decision 2) as a worker-only credential; job types `tunnel_read` and `tunnel_dns` (modes `apply`, `remove`, `move`, `move_back`), and `tunnel_create` and `tunnel_delete` under (a); Move here and Move back as DNS changes outside an apply.
- **ADR 0009:** a route change writes the services file and the target tenants' access files in one change, applied rule first.
- **ADR 0024 section 5:** lb's replacement goes into a protected tenant `edge`, not a public one.

## Out of scope (later)

- Cloudflare Access policies for the hostnames (today's stay as they are in Cloudflare).
- Load balancing, several replicas of the connector, or a second edge VM (the tab's "4 of 4" is one connector's).
- Private network routing (WARP), TCP or SSH routes, and wildcard hostnames.
- Moving Access policies or other per-hostname Cloudflare settings with Move here.
