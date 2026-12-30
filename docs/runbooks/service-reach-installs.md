# Each service once, with only its own rules

What only the homelab can prove for SERVICE-REACH ([spec](../backlog/specs/service-reach.md)): that the destinations each service lists are all it needs. The list was made by reading the roles, and tests can't show a host that was missed. Every step is in the console.

If an install stops on a host that isn't listed, that is the finding. Write down the host and port from **View log**. The service's list is `ansible/roles/<role>/meta/console.yml`.

## Before

1. **A new protected tenant,** for example `reach-test`, with no outbound rules added. Don't use one that has rules already: they would hide a missing row.
2. **Aliases in OPNsense:** `Debian`, `Docker_apt`, `Docker_Hub`, `CloudFront`, `Google_APIS`, `GitHub_git`, `GitHub_api`, `GitHub_content`, `GHCR`, `Cloudflare`. For Ubuntu also `Ubuntu` or `Canonical_Hosts`, with both `archive.ubuntu.com` and `security.ubuntu.com`. Leave `CloudFront` out at first if you don't have it: step 2 below uses that.
3. **`CloudFront` holds address ranges,** not the name `production.cloudfront.docker.com`. With the name, a deploy was still blocked.

A rule is for the whole tenant, so what one step allows is in place for the next. The order below adds a few rows at a time. For a strict test of one service, use a new tenant for it.

## On Debian

| | Do | Expect |
|---|---|---|
| 1 | Request an instance with **Docker**. Leave Docker Hub and its downloads unticked | Review and the approval list Debian and Docker's packages. The rules are applied, then the instance, then Docker |
| 2 | On it, open Install **PostgreSQL** with pg_dump. Without a `CloudFront` alias, its row names the alias to make. Make it, then **Sync now** | The row can be ticked, and what you typed is still there |
| 3 | Install it | Docker Hub, its downloads and Google storage are listed. PostgreSQL runs |
| 4 | On its PostgreSQL tab, **Back up now** | It ends well |
| 5 | On a second instance, install PostgreSQL with **pgBackRest**, and press **Back up now** | Nothing is listed: the rules are the tenant's |
| 6 | On a third, install the **GitHub Actions runner** | GitHub, its API and its downloads are listed, and the line about jobs. The runner is online in GitHub. A job may need more |
| 7 | Install **Cloudflare Tunnel** | Cloudflare on 7844 and its API on 443 are listed. The tunnel is healthy in Cloudflare |
| 8 | Install **Plausible** | GitHub's images is listed. The site opens |
| 9 | Install the **Fleet agent** | Fleet Security is listed, "In fleet, which then takes traffic from reach-test". The approval says so too. The host is online in Fleet Security |

`GitHub_content` is allowed in step 6, so steps 8 and 9 find it in place.

## On Ubuntu

In a second new tenant, as the first one's rules would hide what is missing: Docker, then PostgreSQL with pgBackRest, then the fleet agent. **Expect:** the packages row says Ubuntu, and pgBackRest lists Debian as well, for its image. The runner, the tunnel and Plausible aren't offered on Ubuntu.

## In a public tenant

Install PostgreSQL. **Expect:** nothing is listed, and it installs. For a tunnel, only port 7844 is listed.

## When a part fails

1. **The alias goes.** Make a test alias in OPNsense and sync. In step 2, before `CloudFront` exists, choose the test alias under **Or use another**, and press Install. When it waits for approval, delete the test alias in OPNsense, then approve. **Expect:** nothing is merged, and the page names the alias and can't be approved. Reject it: the tenant's **Network** tab shows no new rule. Then go on with step 2.
2. **The service fails.** Install PostgreSQL in a new protected tenant with **Docker Hub's downloads** unticked. **Expect:** "Without it the install fails" beside the row. After the failure, the page says that the tenant may reach the rest now, and that it stays. Add the rule on the tenant's **Network** tab, then **Try again** and approve. Only the service is installed.
3. **The rules fail.** Don't break OPNsense for this. If it happens, **expect:** the page says that the firewall may be partly changed, no service was touched, and **Try again** adds only what is missing.
4. **The tenant's rules stay locked.** A change that is merged, with its rules not in place, can't be rejected. If anything else in the network project differs from main, its rules are refused each time, and other changes with rules wait for it. Try again doesn't help until that difference is applied from the command line: `tf-config/bin/tf network plan` shows it, and `tf-config/bin/tf network apply` puts it back as main has it. Look at the whole plan first: it lists this change's rules too, which main has already. Then **Try again**.
5. **Two such pull requests merged by hand on GitHub.** The console merges one at a time, but GitHub's own button doesn't wait. Each change is then refused for the other's rules, and names it. The way out is the same as in 4: apply the network project from the command line, which puts the rules of both in place, then **Try again** on each.

## After

Retire the instances. Then remove fleet's inbound rule from `reach-test`, and the tenant. Removing a service leaves its rules, so check the tenant's **Network** tab before you delete anything else.
