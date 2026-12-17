# ADR 0024: Tenant postures: web egress for public only, private takes protected tenants

- Status: Proposed. The owner decided the posture rules on 2026-12-15 (ACCESS-V3); this ADR records them for the owner's approval in the pull request that carries them out. It changes live firewall rules once applied (below, "Consequences"). **Section 5 amended by CLOUDFLARE-TUNNEL-SERVICE (2026-12-17; proposed, for the owner's approval): lb's replacement goes into a protected tenant `edge`, not a public one** (below).
- Decision issue: ACCESS-V3 (#270)
- Requirements: `FR-6.3`, `FR-6.6`, `FR-6.7`, `AC-6.5`
- Amends: [ADR 0021](0021-tenants-one-vlan-each.md) section 2 ("Grant sources by posture") and the HTTP-and-HTTPS rule of its section 5 (change 2's rules)
- Proposes: replacing ADR 0021's proposed `ci` tenant on protected for the runner with a public tenant of its own (section 5; proposed, not built here, and ADR 0021 is not marked superseded for it)

## Context

ADR 0021 section 2 gave each posture its grant sources: public takes other tenants, the legacy networks and the internet; protected the same without the internet; private nothing from other tenants. Section 5 gave every tenant, whatever its posture, HTTP and HTTPS out to the internet (`modules/tenant`'s `web` rule, sequence 8910) after the block of every private range.

Two things didn't fit. A private tenant that takes nothing can't hold a database a protected application reaches, which is what private is for. And HTTP and HTTPS to anywhere on every tenant makes protected and private no tighter than public outbound, against the owner's direction of 2026-12-06 (FR-6.6: protected and private get no implicit egress or ingress).

The owner decided on 2026-12-15, with the ACCESS-V3 mockups (`docs/mockups/console/access-v3*.html`). The approval of the mockups (#265) settled that a private tenant is offered no legacy /24 and no VM on one as a source.

## Decision

### 1. Grant sources by posture

| Posture | Takes grants from | Never from |
|---|---|---|
| Public | any tenant, the legacy /24s and VMs on them, the internet (port forwards) | — |
| Protected | any tenant (public ones included), the legacy /24s and VMs on them | the internet |
| Private | protected tenants | public or private tenants, the legacy /24s or VMs on them, the internet |

- **Public is the only posture that takes the internet inbound.** A port forward goes only to a VM in a public tenant (or still on a legacy /24).
- **Public may reach protected by grant**, and protected keeps taking other tenants and the legacy networks as before.
- **Private takes only protected tenants, by grant.** A grant from a tenant to itself is still refused as already allowed.
- **The legacy networks keep today's behaviour.** A VM still on a legacy /24 takes every kind of source, as before tenants.

### 2. Egress by posture

- **Public** keeps HTTP and HTTPS out to the internet built in: `modules/tenant`'s `web` rule (sequence 8910, ports 80 and 443), and before it the block of every private range (`private`, 8900: `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`).
- **The private-range block goes with the web rule (owner, 2026-12-16).** It exists only so that public's 80/443-to-anywhere rule reaches the internet and never a private network. Grants (5000) come before it, and the final block (9000) already drops everything else, so for a posture whose egress is explicit it does nothing: fewer rules, since all egress is explicit. A protected or private tenant has neither.
- **Protected and private** have no implicit web rule and no private-range block. Every outbound flow is a grant: to an OPNsense alias the owner made (FR-6.5), or to another VM's exposed port (a grant in that VM's access file, which its posture must take).

### 3. What every tenant keeps, whatever its posture

- DNS (53) to its gateway, sequence 4100, and time (NTP 123/udp, NTS-KE 4460/tcp) to anywhere, 4110;
- the baseline (`tenant_baseline` in the network project's `networks.auto.tfvars`), 4120;
- SSH in from each management network (`tenant_management`): the worker's Ansible and the runner's Kamal;
- the block of the rest (9000).

### 4. Where it's enforced

In three places that say the same, changed together:

- the console: `AccessPosture` is the one place it is written (`ACCEPTED`, `TENANT_SOURCES`, `WEB_EGRESS`); the Add inbound rule drawer, `AccessRequest`, a move into a tenant and the generated access file read it there;
- `modules/access` (and `modules/tenant_access` since ACCESS-PORTS, for a tenant's own file): a VM in a private tenant takes only grants from tenants whose posture (the network project's `local.tenant_access`) is protected, and the plan fails otherwise;
- `modules/tenant`: the `web` rule and the `private` block exist only for a public tenant, keyed by port and by range as before, so a public tenant's rules keep their state addresses and a protected or private tenant's five are destroyed.

A grant that a posture refuses is refused, never dropped: the console won't write it, the generated access file's check raises, and the network project's plan fails with the posture's message until the grant is revoked.

### 5. lb and the runner (proposed, not built here)

cloudflared (lb) and the GitHub runner each go into a public tenant of their own: lb takes no internet inbound (the tunnel is outbound) and reaches protected tenants by grant; the runner reaches what it deploys by grant and SSH, through `tenant_management`. This replaces ADR 0021's protected `ci` tenant. Moving them is separate work.

## Rejected

- **Private also taking the legacy /24s and VMs on them.** The owner's approval of the mockups (#265) read "only from protected tenants" strictly: a source on a legacy /24 moves into a protected tenant first.
- **Keeping HTTP and HTTPS out for protected, narrowed to mirrors.** Destinations are the owner's aliases (FR-6.5); a built-in list would be a second, hidden one.
- **Dropping a refused grant on the next plan.** It would cut a flow without anyone seeing why.

## Consequences

- **Applying it removes `opw t_<name> out 80` and `out 443`, and the three `opw t_<name> block <range>` rules, from every protected and private tenant.** Their VMs then reach the internet only through grants to aliases. Each such tenant needs its outbound grants applied first (the pull request lists them per tenant); the order is: the owner creates the aliases in OPNsense, the grants are added through the Access tab and applied, then this change is applied.
- A tenant's outbound grants are still kept in one of its VMs' access files (`AccessRules#egress_holder`, ACCESS-V3 part 1). A file of the tenant's own (`access_tenant_<name>.tf`) is the better home, so retiring or moving a VM never takes them along; that is later work. Done by ACCESS-PORTS (proposed): the tenant's file holds its outbound rules, and its posture limits are enforced there as here, by the console, the generated file's check and `modules/tenant_access`.
- Package mirrors, image registries and the fleet agent's API become explicit for protected and private tenants: as grants, or, for what every tenant needs, as `tenant_baseline` entries. What a VM reaches outbound depends on what it runs, so the list is by need:
  - **always:** the Debian mirrors (`deb.debian.org`, `security.debian.org`, 80 and 443) for apt and unattended-upgrades; with the docker role, `download.docker.com`; with Kamal, the image pulls (`ghcr.io`, `pkg-containers.githubusercontent.com`, `registry-1.docker.io`, `auth.docker.io`, `production.cloudflare.docker.com`); the application's own hosts;
  - **with the postgres image:** the Debian mirrors again, for `apt-get` inside its pgBackRest build;
  - **with the fleet agent (`fleet_agent = true`):** `raw.githubusercontent.com` 443 at first boot (`modules/cloud-init`'s `fleet-enroll.sh` fetches the trust roots and the release key there; without it enrollment fails), then fleet-cmdb's agent API;
  - **with database backups (pgBackRest to GCS):** `storage.googleapis.com` and `oauth2.googleapis.com` 443.
- Moving a VM from a legacy /24 into a protected or private tenant takes away its HTTP and HTTPS out; the Move card warns, and its outbound rules go first.
- `AC-6.5` holds as before; a private tenant's VM is reachable from a protected tenant once a grant is applied, and never from a public one.

## Amendment proposed: the tunnel's tenant is protected (CLOUDFLARE-TUNNEL-SERVICE, 2026-12-17; proposed, for the owner's approval)

Section 5 proposed a public tenant of its own for cloudflared (lb). The owner decided on 2026-12-17 that its replacement, a VM running the Cloudflare tunnel service, goes into a new **protected** tenant, `edge`. The runner's own public tenant (section 5, SERVICE-TABS-RUNNER) is unchanged.

- **cloudflared takes nothing inbound** and dials out only, so public's one extra, the internet inbound, is of no use to it, and public's built-in HTTP and HTTPS to anywhere (section 2) would be more than it needs.
- **Protected makes its egress explicit** (section 2): Cloudflare on 7844 tcp and udp (the tunnel's connections, QUIC or HTTP/2) and on 443 (Cloudflare's API), to the owner's OPNsense alias `Cloudflare` (which holds Cloudflare's published ranges, the tunnel edges included; the owner confirms or makes a narrower one); the Debian mirrors; the release download host at install. Each is an outbound rule on edge's Access tab.
- **Private tenants can still be targets:** a private tenant takes grants only from protected tenants (section 1), so a route to a private VM is allowed from `edge`, and would be refused from a public tenant.
- **Its reach is the routes:** each route adds its VM port to the source-`edge` rule in the target's tenant (ADR 0009's amendment), so the tunnel reaches only what it serves, unlike lb on the protected /24, where a hand-made pass-to-any rule lets it reach every tenant.
- The edge tenant holds only tunnel VMs: a rule's source is the whole tenant.
