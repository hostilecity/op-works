# UBI-REQUEST: choose the operating system when creating a VM

Implementation details for the GitHub issue with this key. Requirements: FR-8.5, FR-8.6. Uses UBI-ROLES' `platforms`. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md). Screens: [ubi-request-choose.html](../../mockups/console/ubi-request-choose.html) and the others beside it (2026-12-27, not approved yet), which replace UBI-MOCKUPS' `request.html` and `instance.html` for this.

## Drawn on 2026-12-27, for the owner's approval

The console changed since UBI-MOCKUPS: Request instance has steps, and NEW-LOOK changed the lists and pages. Drawn again only where something is missing.

| Page | What is new |
|---|---|
| `ubi-request-choose.html` | The Instance step starts with the operating system, none chosen. The rest can't be filled in yet. |
| `ubi-request.html` | Ubuntu chosen |
| `ubi-request-refused.html` | Continue without one: "Choose an operating system". A family with no image can't be chosen: "No image yet". |
| `ubi-request-services.html` | A service that Ubuntu doesn't have yet, and what a change of system removed |
| `ubi-request-not-offered.html` | A waiting request whose family was turned off: it can't be approved |
| `ubi-settings.html` | A System line in the instance's Settings, with its support's end |
| `ubi-support-ends.html` | From 90 days before that, in the header too. An image that was retired since says so. |
| `ubi-unknown.html`, `ubi-unknown-choose.html` | An instance whose system isn't known, and saying what it runs |
| `ubi-resize.html` | The system, read-only, in Resize |

**Built already, so not drawn:** Instances' System column and its filter, with Unknown; the System fact in an instance's header, red once support ended; the image's version in Settings; the system and image on a request's Review and on its change's page; Images' card for each family.

**Out of date below:** the fleet agent's checkbox. Its release is chosen at install (FR-1.5), and Ubuntu gets it from release 0.2.0 (pull request #625), so it isn't drawn as unavailable. A family without a first release keeps today's "Not offered" on the agent's card. The console has no API for requests, so the points about one don't apply.

**Open questions, with what is proposed:**

1. **Which image does a request get?** Below: the newest default when it is approved. Built since: the image is fixed when it is requested, and the approval is for exactly that plan. *Proposed: keep it as built.*
2. **Is a family that is off shown in the request?** Below and FR-8.5 say both "each enabled family" and that a disabled one says why. *Proposed: leave it out; Images says that it isn't offered.*
3. **Does Resize need the line with the system?** The page behind it says so twice. *Proposed: leave it out.*
4. **Where else does support ending soon show?** Below: only the instance's page. *Proposed: on Instances in place of the image's age, and in "Needs you" once per system, not per instance.*
5. **Can a system that was chosen by hand be corrected?** *Proposed: yes, Choose becomes Change, only for one chosen by hand.*

## Scope

- **The request form gains an "Operating system" choice** before size and services: one card per family in `config/image_families.yml` order, showing the family's name, the current default image's version and age, and its support end. No family is preselected (OQ-14): the requester picks one, and the rest of the form stays disabled until they do.
- **`VmRequest` gains `family`**, validated against the enabled families. The request resolves the family's current default image when it is approved, not when it is drafted, and records the image version it used.
- **`guest_id` comes from the family**, replacing `VmRequest::GUEST_ID`. `Generated::InstanceFile` writes the family's guest ID and the chosen image's OVF path.
- **Services are filtered by the chosen OS.** A service whose role's `platforms` (UBI-ROLES) leaves out the family stays visible but disabled, with "Not available on Ubuntu 26.04 yet". Switching OS keeps the selected services that still apply and lists the ones it dropped in a notice above the services.
- **Fleet enrollment** is offered only when the pinned agent version is at least the family's `fleet_agent_since`. Otherwise the checkbox is disabled with "The fleet agent doesn't support Ubuntu 26.04 yet", and a request can't turn it on through the API either.
- **Instances list** gains an OS column (chip with the family's short name, plus the image version on hover) and a filter by family. Instances whose family is unknown show "Unknown" and are included in "All".
- **Instance page** shows the OS, the image version it was built from and the support end, with a warning from 90 days before support ends.
- **Resize keeps the OS.** A resize or service change never changes the family, and a rebuild (FR-7.2) stays within it; the form shows it read-only. Changing OS means a new VM (ADR 0020 "Rejected").

## Edge cases

- **A family with no promoted image.** Its card is disabled with "No image yet". It can't be chosen.
- **A family disabled after a request was drafted.** Approval refuses with "Ubuntu 26.04 isn't offered any more" and the request goes back to the requester.
- **The default image changes between drafting and approval.** Approval uses the newest default and the request's page says which version was used.
- **An image retired while the VM exists.** The instance keeps showing the version it came from, marked retired.
- **Past support end.** The family can't be chosen for new VMs; existing instances show a red warning. The family isn't removed (see UBI-FAMILIES).
- **The API and the form agree.** A request through the API with an unknown, disabled or imageless family gets a 422 with the same messages; a request with no family gets a 422 with "Choose an operating system".
- **Old requests and instances** (made before families) show Debian 13, backfilled by UBI-FAMILIES. An instance imported later by hand shows "Unknown" and offers the owner a family choice on its page.
- **Name rules don't depend on the OS.** Hostnames are validated the same way for both.

## Test notes

- Request specs for each refusal above and the API's 422s.
- System specs: picking Ubuntu disables an unsupported service and the agent checkbox; switching back restores them.
- The generated instance file's guest ID and OVF for each family.
- 100% coverage, as for every console change.
