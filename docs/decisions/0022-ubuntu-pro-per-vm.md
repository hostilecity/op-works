# ADR 0022: Ubuntu Pro per VM, ESM only, attached after first boot

- Status: Proposed (owner's request of 2026-12-08)
- Decision issue: DEC-22 (UBI-PRO)
- Requirements: `FR-8.8`, `FR-8.5`, `FR-8.6`, `NFR-1`, `AC-8.6`
- Amends: [ADR 0020](0020-image-families-ubuntu-2604.md) (its rejection of Ubuntu Pro now covers the images only)
- Depends on: a paired fleet-cmdb change to its [ADR 0036](https://github.com/hostilecity/fleet-cmdb/blob/main/docs/decisions/0036-ubuntu-2604-lts.md) baseline (its decision 14), since B4 says no Pro; and fleet-cmdb's Ubuntu agent (#381) and its own UB-PRO work, without which Pro hosts stay deviations there (its decision 1)

## Context

The owner wants to attach an Ubuntu Pro subscription to an Ubuntu VM when configuring it (2026-12-08). The owner chose ESM Infra and ESM Apps only, and an allowed "Pro attached" variant in fleet-cmdb rather than a deviation. ESM Apps brings security fixes for universe, where `minisign` lives (OQ-12).

Livepatch was considered and left out by the owner, because it ships only as a snap. Enabling it installs snapd, and the images purge snapd to meet fleet-cmdb's B7.

ADR 0020 rejected Pro on the images, because it would put a token in the image pipeline. That stays true: a token baked into an image would be shared by every clone.

## Decision

### 1. Opt-in per Ubuntu VM, never in the image

- **The images stay unattached.** The image pipeline never sees a token, and the Baseline gate still checks "not attached".
- **The request.** For the Ubuntu family, the request form and the VM's page offer "Attach Ubuntu Pro (ESM Infra, ESM Apps)". Debian VMs don't show it.
- **The record.** The instance records `pro: true` or `false` and the last attach status it read.

### 2. The token is an integration, sealed to the worker

- **The integration.** Settings → Integrations gains "Ubuntu Pro": the subscription token, and the number of machines the owner gives op-works. The free personal tier covers 5, and the owner may use some elsewhere.
- **The secret.** The token is sealed to the worker like every credential (P1-INTEGRATIONS). It never goes into git, a pull request, Terraform state, cloud-init user data, guestinfo or a log.
- **The check.** It only checks the token's form. Validating it with Canonical would register a machine.

### 3. Attach over SSH after first boot

The worker runs a new playbook, `ansible/pro.yml`, with an `ubuntu_pro` role over SSH, as it runs `sizes.yml` and `backups.yml`. The role is not a catalog service (no `meta/console.yml`), so it can't be picked as a service, and the job checks the family itself:

- **Token delivery.** The worker opens the integration's credential, masks it in the run's log (`log.add_secret`), and passes it to Ansible only in the environment (`OP_WORKS_PRO_TOKEN`), as it passes every secret. On the VM, the role writes an attach config holding the token, and only ESM Infra and ESM Apps to enable, to a mode-0600 file in `/run`. It runs `pro attach --attach-config <file> --assume-yes --format json`, then removes the file. Tasks that touch the token use `no_log`, and a separate task prints only the error codes and messages from the JSON.
- **Services.** Livepatch and everything else stay off. The role checks that `pro status` shows the machine attached and that the services whose status is `enabled` or `warning` are exactly ESM Infra and ESM Apps (others may be `disabled` or `n/a`). The images' snapd pin at -10 is what guarantees Livepatch can't install snapd.
- **Updates.** It adds the ESM security origins to `Unattended-Upgrade::Origins-Pattern` in `/etc/apt/apt.conf.d/53op-works-pro`, which sorts after the harden role's `52homelab-unattended-upgrades`, since that file clears the lists. Without this, ESM fixes would never install unattended.
- **Toggling.** Ticking the box on a running VM attaches the same way. Unticking it runs `pro detach --assume-yes`.

### 4. Detach frees the seat

- **Retiring.** Retiring a VM detaches it before the VM is destroyed. If the VM can't be reached, the retire still goes ahead and tells the owner to remove the machine in the Pro dashboard.
- **Rebuilding.** Rebuilding (FR-7.2) detaches the old VM and attaches the new one.
- **Seats.** A seat is reserved before attaching, under a lock (`pro_state`: attaching, attached, detaching), and freed only after a verified detach or a retire. An attach beyond the integration's number is refused, with the reason. A VM retired while unreachable keeps its seat counted until the owner confirms they removed it in the Pro dashboard.

### 5. fleet-cmdb's baseline gains a "Pro attached" variant

Following fleet-cmdb's decision 14, the op-works change links a fleet-cmdb pull request that adds the variant:

- **B4:** attached is allowed, with exactly ESM Infra and ESM Apps enabled and Livepatch off.
- **B3:** the ESM apt sources from `esm.ubuntu.com` are allowed on an attached host.

Everything else (B1, B2, B5 to B10) is unchanged; in particular there are no snaps.

### 6. Egress

An attached VM reaches `contracts.canonical.com` and `esm.ubuntu.com` on 443. Under default deny (FR-6.6), the baseline allows these from a generated alias (proposed). For VMs in tenants, the alias lists the tenants holding an attached VM, since inside a tenant one VM can't be a source (ADR 0021), so the tenant's other VMs reach those hosts too. VMs still on legacy networks are listed by host alias. ACCESS-DEFAULT-DENY generates the rule.

## Rejected

- **Livepatch:** it needs snapd, which the images purge for B7 (owner, 2026-12-08).
- **Attaching through cloud-init's `ubuntu_pro` module:** the token would sit in user data, guestinfo and Terraform state.
- **Pro in the image:** the token would sit in the pipeline and be shared by every clone (ADR 0020).
- **USG and FIPS:** not asked for. USG overlaps the harden role, and FIPS replaces the kernel.

## Consequences

- ESM fixes for universe packages (`minisign` among them) reach attached VMs; fleet-cmdb stops showing those flaws as Pro-only there.
- An attached VM's apt sources and Pro status differ from an unattached one's, which the fleet-cmdb variant records.
- Machines beyond the subscription's count are refused, not attached silently.
