# UBI-REQUEST: choose the operating system when creating a VM

Implementation details for the GitHub issue with this key. Requirements: FR-8.5, FR-8.6. Uses UBI-ROLES' `platforms`. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md). Screens: UBI-MOCKUPS (`request.html`, `instances.html`, `instance.html`).

## Scope

- **The request form gains an "Operating system" choice** before size and services: one card per family in `config/image_families.yml` order, showing the family's name, the current default image's version and age, and its support end. The default family (OQ-14; Debian until decided otherwise) is preselected.
- **`VmRequest` gains `family`**, validated against the enabled families. The request resolves the family's current default image when it is approved, not when it is drafted, and records the image version it used.
- **`guest_id` comes from the family**, replacing `VmRequest::GUEST_ID`. `Generated::InstanceFile` writes the family's guest ID and the chosen image's OVF path.
- **Services are filtered by the chosen OS.** A service whose role's `platforms` (UBI-ROLES) leaves out the family stays visible but disabled, with "Not available on Ubuntu 26.04 yet". Switching OS keeps the selected services that still apply and lists the ones it dropped in a notice above the services.
- **Fleet enrollment** is offered only when the pinned agent version is at least the family's `fleet_agent_since`. Otherwise the checkbox is disabled with "The fleet agent doesn't support Ubuntu 26.04 yet", and a request can't turn it on through the API either.
- **Instances list** gains an OS column (chip with the family's short name, plus the image version on hover) and a filter by family. Instances whose family is unknown show "Unknown" and are included in "All".
- **Instance page** shows the OS, the image version it was built from and the support end, with a warning from 90 days before support ends.
- **Resize keeps the OS.** A resize or service change never changes the family, and a rebuild (FR-7.2) stays within it; the form shows it read-only. Changing OS means a new VM (ADR 0020 "Rejected").

## Edge cases

- **A family with no promoted image.** Its card is disabled with "No image yet". It can't be preselected; if the default family has no image, nothing is preselected and the form says why.
- **A family disabled after a request was drafted.** Approval refuses with "Ubuntu 26.04 isn't offered any more" and the request goes back to the requester.
- **The default image changes between drafting and approval.** Approval uses the newest default and the request's page says which version was used.
- **An image retired while the VM exists.** The instance keeps showing the version it came from, marked retired.
- **Past support end.** The family can't be chosen for new VMs; existing instances show a red warning. The family isn't removed (see UBI-FAMILIES).
- **The API and the form agree.** A request through the API with an unknown, disabled or imageless family gets a 422 with the same messages; a request with no family uses the default.
- **Old requests and instances** (made before families) show Debian 13, backfilled by UBI-FAMILIES. An instance imported later by hand shows "Unknown" and offers the owner a family choice on its page.
- **Name rules don't depend on the OS.** Hostnames are validated the same way for both.

## Test notes

- Request specs for each refusal above and the API's 422s.
- System specs: picking Ubuntu disables an unsupported service and the agent checkbox; switching back restores them.
- The generated instance file's guest ID and OVF for each family.
- 100% coverage, as for every console change.
