# Give image builds a tenant

Image builds and test boots run on the legacy **Protected Network** today. This moves them into a tenant of their own (LEGACY-TENANT-MOVES, #357). **Nobody has run these steps yet.** They change nothing until step 4.

A build makes up to three throwaway VMs there, one after the other: `check-<version>`, the build VM (`<version>`) and `test-<version>`.

## 1. Make the tenant

**Tenants**, **Create tenant**: posture **Protected**, any name. It holds no instances. Its page shows its port group, `t_<name>`, and its interface once it's ready.

## 2. What it must allow

Built into every tenant: an address (DHCP), DNS, time, and SSH from `tenant_management`. The rest are rules you add on its **Network** tab, all TCP:

| The VMs reach | Port | For | Rule |
|---|---|---|---|
| The console's preseed server, `IMAGE_BUILD_HTTP` | Its port, such as 8800 | The installer's answers | Below |
| `deb.debian.org` | 80 | Debian's packages, security updates too | Outbound, to the alias `Debian` |
| `archive.ubuntu.com` and `security.ubuntu.com` | 80 | Ubuntu's packages and security updates. Only for Ubuntu builds | Outbound, to an alias you make with both names |
| `raw.githubusercontent.com` | 443 | The fleet agent's keys, in the test boot | Outbound, to the alias `GitHub_content` |
| Fleet Security | 443 | The agent release, in the test boot | Outbound, to **An instance's exposed port**: fleet's HTTPS |

**The preseed server:**

- **While the console is on the legacy network:** an outbound rule to an OPNsense alias you make with the console's address.
- **Once the console is in its own tenant:** expose the port on the console's instance, and make the outbound rule to that exposed port.

**Not needed:** the VMs never reach ESXi. The console does, as it does now. The console also downloads the ISOs itself. Ubuntu's time servers (UDP 123 and TCP 4460) are among what every tenant allows.

## 3. The console's SSH

Packer signs in to the build VM from the console, so the console's network must be in `tenant_management` (`tf-config/projects/network/networks.auto.tfvars`). The legacy protected network is there today. The console's own tenant is added when it moves ([move-console-to-tenant.md](move-console-to-tenant.md), step 3).

## 4. Switch

1. In GitHub, the `console` environment's **variables**: `IMAGE_BUILD_NETWORK`, the port group's name, `t_<name>`.
2. Actions, **Deploy**, **Run workflow** on `main`.
3. **Images**, **Build now**.

**Check:** the build's log says "Network t_<name>: a VM there reaches what a build needs, and the worker reaches it.", and the build passes.

Before each build the console makes `check-<version>` there from an image of the same system, and tries every row above that system needs. If one fails, the build stops within minutes and says which:

| It says | Look at |
|---|---|
| "VMs on network … can't reach" a host | That host's rule in step 2. "no address in DNS": the tenant's DNS |
| "The console can't reach VMs … over SSH" | Step 3 |
| "got no address", after about 5 minutes | The tenant's DHCP in OPNsense: **Services → Kea DHCP → Kea DHCPv4** has its subnet, and Kea runs |
| "couldn't be checked: Terraform couldn't create or start" | The port group's name, and that the console's ESXi account may use it. The run's log has Terraform's own words: a wait for an address that timed out is DHCP, as above |
| "couldn't be removed" | Delete `check-<version>` in the ESXi host client, then build again |

If Fleet Security's releases can't be read, the last two rows of step 2 aren't tried, as the test boot skips them too. With no image of that system yet, nothing is checked: before the first Ubuntu build, look by hand ([ubuntu-image.md](ubuntu-image.md)).

**To go back:** remove `IMAGE_BUILD_NETWORK` and run Deploy again.
