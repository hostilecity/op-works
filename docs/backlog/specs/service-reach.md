# SERVICE-REACH: every service says what it must reach, and allows it in the same change

Implementation details for the GitHub issue with this key. Requirements: FR-4.1, FR-6.5. Decisions: [ADR 0024](../../decisions/0024-tenant-postures-explicit-egress.md), ADR 0016. Chosen by the owner on 2026-12-27. Screens: [reach-install.html](../../mockups/console/reach-install.html) and the others beside it (approved 2026-12-27).

Before this, only the tunnel's dialog compared what it needs with the tenant's rules, and it couldn't add them. Docker, PostgreSQL, its backups and the runner said nothing. On a protected tenant their install failed halfway, on the first host that is blocked.

## Drawn

| Page | What it shows |
|---|---|
| `reach-install.html` | Install PostgreSQL in a protected tenant: what is missing, ticked |
| `reach-no-alias.html` | OPNsense has no alias for one of them |
| `reach-busy.html` | The tenant's rules are in another change that isn't done |
| `reach-request.html` | Request instance, Services: one list for all the ticked services |
| `reach-approve.html` | The change to approve: the service, and what the tenant may reach |
| `reach-failed.html` | The rules are in place, the service isn't |
| `reach-public.html` | PostgreSQL in a public tenant: nothing is shown |
| `reach-public-tunnel.html` | A tunnel in a public tenant: only port 7844 |

Only what is missing is listed. What is in place is one line. A tenant that can reach it all shows nothing.

The list takes the place of the tunnel's table, the callouts on the dialogs and on the request's cards, and "Needs outbound to…" on the Services tab.

## One change can hold both

A service is in the tenant's own Terraform root and services file. An outbound rule is in the tenant's file in the **network** project. The console already has changes over several roots (a move, a rename, an access list), and a tunnel's services change already has one approval for a services check and a Terraform plan together. This is the same:

- **One pull request** with the services file and `access_tenant_<name>.tf`, made by `TenantAccessRequest`'s own code, with its checks.
- **One approval,** for both: the hash covers the network plan and the service's. If main changed either since, it asks again, as a tunnel's change does.
- **The rules are applied first,** then the service. For a request: the rules, then the instance, then its services.
- **The network plan may only add these rules,** each exactly as said: from whom, on which interface, to what, and which ports and protocol. Anything else in it is refused, as for an access change today.
- **If the rules fail,** nothing else starts. **If the service fails,** the rules stay, and the page says so. Try again finds them in place.
- **Rejecting it** leaves no rule behind. Once it is merged and its rules aren't applied yet, it can't be rejected, since main has them: Try again is the way on.
- The network project's lock is held only while the rules are applied.

Every instance in the tenant gets the rule, not only this one. That is how outbound rules work, so the dialog and the approval both say it.

## What each service reaches

`meta/console.yml` gets a list in place of `egress`' words: a name, a short reason, the hosts, the port, and the aliases that count for it, the first being the one to suggest. Read from the roles:

| Service | Destination | Port | Alias |
|---|---|---|---|
| Docker | The distribution's packages: `deb.debian.org`, which has the security updates too in our images | 80 | `Debian` |
| | `download.docker.com` | 443 | `Docker_apt` |
| | Not ticked, for images that are run later: Docker Hub and its downloads | 443 | as PostgreSQL |
| PostgreSQL | The distribution's packages (`python3-docker`) | 80 | `Debian` |
| | Docker Hub: `registry-1.docker.io`, `auth.docker.io` | 443 | `Docker_Hub` |
| | Its downloads: `production.cloudfront.docker.com` | 443 | `CloudFront` |
| Backups | The distribution's packages | 80 | `Debian` |
| | `oauth2.googleapis.com`, `storage.googleapis.com` | 443 | `Google_APIS`, `Google_IPv4_Ranges` |
| | pgBackRest only: Debian's packages, inside its image's build, on Ubuntu too | 80 | `Debian` |
| Runner | The distribution's packages | 80 | `Debian` |
| | `github.com` | 443 | `GitHub_git` |
| | `api.github.com` | 443 | `GitHub_api` |
| | Its release: `release-assets.githubusercontent.com` | 443 | `GitHub_content` |
| Tunnel | Cloudflare's edge: `region1.v2.argotunnel.com`, `region2.v2.argotunnel.com` | 7844 TCP and UDP | `Cloudflare` |
| | Cloudflare's API, and `pkg.cloudflare.com` | 443 | `Cloudflare`, `pkg_cloudflare_com` |
| | The distribution's packages | 80 | `Debian` |
| Plausible | `ghcr.io` | 443 | `GHCR` |
| | `pkg-containers.githubusercontent.com` | 443 | `GitHub_content` |
| | Docker Hub and its downloads | 443 | as PostgreSQL |
| Fleet agent | The distribution's packages | 80 | `Debian` |
| | `raw.githubusercontent.com` | 443 | `GitHub_content` |
| | fleet-cmdb's API | 443 | none: a rule in the tenant of its instance |

A row's aliases are alternatives: a rule to any one of them counts. Hosts that sit in different aliases are therefore rows of their own, as GitHub's are.

- **Docker Hub's downloads are a row of their own.** This is what stopped a real deploy. The tenant had a rule to `Docker_Hub`, and that alias had the name `production.cloudfront.docker.com`, but it was still blocked. The likely reason: a content network answers each lookup with other addresses, so OPNsense and the instance didn't have the same ones. What worked was an alias of CloudFront's address ranges. Those serve other sites too, and the row says so.
- **On Ubuntu** the packages come from `archive.ubuntu.com` and `security.ubuntu.com` (aliases `Ubuntu`, `Canonical_Hosts`). The list follows the instance's system.
- **The runner's jobs reach more than its install,** and GitHub's names have wildcards that an alias can't follow. To take jobs it also talks to hosts under `actions.githubusercontent.com`. So in a protected or private tenant its list ends with one more line, not drawn: "Jobs need more of GitHub than an alias can hold. A public tenant suits it better." The runner's guide has the rest.
- **It follows the choices:** no Google storage without backups.
- **A service that adds another** (PostgreSQL adds Docker) lists both, each destination once.

The table comes from reading the roles. Before this is done, each service is installed once in a protected tenant that has only its rows, and the table is corrected from that: [the steps](../../runbooks/service-reach-installs.md).

## In place, missing, no alias

- **In place:** a public tenant for 80 and 443 over TCP, or a rule to one of the row's aliases that covers the port and protocol. Names are compared without case, as the tunnel's table does.
- **Missing:** OPNsense has one of the row's aliases, but the tenant has no rule to it. Ticked at first. Unticking is allowed, and says "Without it the install fails".
- **No alias:** the last sync found none of them. The console never makes an alias (ADR 0016), so the row names the one to make, with Sync now, which keeps what was typed. Another alias can be chosen instead, as the right one may have another name. The row says which hosts it has to hold.
- **The console knows an alias's name, not what is in it.** So "in place" means that the rule is there, not that the host answers.
- A row that can't be allowed doesn't stop the install, since a rule the console doesn't recognise may cover it.

## Edge cases

- **Another change to the tenant's rules is open.** A file has one open change at a time, so the reason takes the button's place, with a link. With nothing missing, the install goes on as usual.
- **A legacy tenant** has no rules of its own here. Nothing is shown.
- **The alias goes away** between the request and its approval: the plan is refused, naming it.
- **Two changes with rules, in different tenants.** Once a change is merged and its rules aren't in place, another with rules isn't merged before it is done: each plan would hold the other's rules, and be refused for them. The page names the one that comes first. A move, a rename with rules and a tenant's deletion wait for it too.
- **Two services are being installed in one tenant.** The second waits for the first only if both add rules.
- **Removing a service leaves its rules,** as another instance may need them.
- **Old services files** aren't touched. Nothing is checked for services that are installed already, nor when a service's settings change: going from pg_dump to pgBackRest on Ubuntu needs a rule to `Debian`, which isn't listed then.
- **A change opened before this was deployed** has no rules of its own, and is approved and applied as before.
- **OPNsense is asked for its aliases** before the pull request and again before the merge. If it can't be reached, nothing is pushed or merged.

## Tests

- Each posture with each service: what is listed, and nothing for a public tenant except the tunnel's 7844.
- The order: rules, instance, services. A failure at each step, and Try again after it.
- The approval is refused once either plan changed. A network plan that changes anything else is refused.
- `reach` in every catalog entry has a host, a port and an alias, and each host in a role's files is in its list.

## Decided by the owner, 2026-12-27

1. **Installing Docker also offers Docker Hub and its downloads,** for the images that are run later. They are listed and not ticked.
2. **A missing alias doesn't stop an install.** The row names the one to make.
3. **The fleet agent's API is on another instance, so its rule goes in that instance's tenant.** The same change adds it there. The approval says that the other tenant takes traffic from this one.
4. **Removing a service leaves its rules,** for now.
