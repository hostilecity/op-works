# UBI-PRO: attach Ubuntu Pro to an Ubuntu VM

Implementation details for the GitHub issue with this key. Requirements: FR-8.8, AC-8.6. Decision: [ADR 0022](../../decisions/0022-ubuntu-pro-per-vm.md).

## Scope

- **Mockups first:**
  - Settings → Integrations: an "Ubuntu Pro" card with the token field (write-only), the machine count, and "N of M attached".
  - `request.html`: under the Ubuntu card, "Attach Ubuntu Pro (ESM Infra, ESM Apps)", with its disabled reasons.
  - `instance.html`: a Pro line on the OS card (attached, services, last checked), and Attach or Detach.
- **Integration `ubuntu_pro`:** token (sealed to the worker, never shown again) and `machines` (1 or more). The check verifies only the token's form and states that the token is validated at the first attach.
- **`instances.pro`** (boolean) and `pro_status` (the services `pro status --format json` reported, and when). `VmRequest#pro`, valid only for the Ubuntu family.
- **Role `ansible/roles/ubuntu_pro`** (platforms `[ubuntu2604]`), run by the worker after the first-boot services run, or on its own from the instance page:
  - **Attach:**
    - Write `/run/op-works-pro.yaml` (mode 0600, root) with `token:` and `enable_services: [esm-infra, esm-apps]`.
    - Run `pro attach --attach-config /run/op-works-pro.yaml`, then remove the file in an `always` block.
    - Every task that sees the token sets `no_log: true`, and the token reaches Ansible as an extra var from the worker's memory, never on disk on the worker.
  - **Verify:** `pro status --format json` shows attached, with `esm-infra` and `esm-apps` enabled and `livepatch` (and everything else) disabled; otherwise the run fails, naming the service.
  - **Unattended upgrades:** a drop-in adds `origin=UbuntuESM,archive=${distro_codename}-infra-security` and `origin=UbuntuESMApps,archive=${distro_codename}-apps-security` to the allowed origins. These are the origins UBI-SPIKE or this issue records from `apt-cache policy` on an attached VM.
  - **Detach:** `pro detach --assume-yes`, then remove the drop-in.
- **Runs:**
  - Requesting with Pro attaches after the services run.
  - The instance page's Attach and Detach are change requests with a fresh second factor, like a services change.
  - Retiring detaches first, and goes on with a warning if the VM is unreachable.
  - Rebuilding detaches the old VM and attaches the new one.
- **Seats:** an attach is refused when the count of instances with `pro: true` reaches `machines`, naming both numbers.
- **fleet-cmdb:** the pull request body links the fleet-cmdb pull request adding the "Pro attached" variant (UBI-FLEET's check enforces the line).
- **Egress (proposed):** a generated `opw_pro_attached` alias of attached VMs' host aliases, with a baseline rule to `contracts.canonical.com` and `esm.ubuntu.com` on 443, once default deny is on.

## Edge cases

- **No integration:** the checkbox is disabled with "Set up Ubuntu Pro in Settings → Integrations first".
- **Seats used up:** disabled with "N of N machines attached".
- **Debian VM:** not shown. The API refuses `pro` with a 422.
- **A bad or expired token:** the attach fails with Pro's message; the token itself is never printed. The VM is left unattached and `pro: false`, and the run's page says to update the integration.
- **The VM can't reach Canonical** (egress): the attach times out with the hosts it needed.
- **Livepatch auto-enabled** by a future Pro client default: the verify step fails, and the role runs `pro disable livepatch` before failing, so no snapd is installed.
- **Pro already attached by hand** on the VM: the role detects it, records the status, and refuses to re-attach; the owner detaches first.
- **Retire while unreachable:** the seat stays used in Canonical's dashboard until the owner removes it; the console counts the instance as gone.
- **Token rotated in the integration:** existing attachments keep working; only new attaches use the new token.
- **Clones and rebuilds:** images are never attached, so no clone shares a machine token. The Baseline gate still checks "not attached".

## Test notes

- Specs:
  - the integration (token sealed, form check);
  - the request and instance toggles and every disabled reason;
  - the seat count;
  - the retire and rebuild ordering;
  - a check that no token appears in generated files, run logs or Terraform variables, by a test that greps them for a fake token.
- ansible-lint on the role. A molecule-style or recorded run on an Ubuntu test VM for attach, verify, unattended origins and detach.
