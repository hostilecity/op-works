# UBI-FAMILIES: image families in the console

Implementation details for the GitHub issue with this key. Requirements: FR-8.1, FR-3.1, FR-3.3, AC-8.4. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md).

## Scope

- **`config/image_families.yml`**, checked at boot (a malformed file stops the app, with the reason):
  ```yaml
  families:                       # no default: the requester always picks (OQ-14)
    debian13:
      label: Debian 13
      os: debian
      release: "13"
      guest_id: debian11_64Guest    # this ESXi host has no newer Debian ID (OQ-5)
      template: debian13.pkr.hcl
      support_ends: 2028-08-31      # about three years after 2025-08-09; set from Debian's announced date (LTS runs to 2030)
      enabled: true
      fleet_agent_since: "0.1.0"    # every release supports Debian 13
    ubuntu2604:
      label: Ubuntu 26.04 LTS
      os: ubuntu
      release: "26.04"
      guest_id: ubuntu64Guest       # confirmed by UBI-SPIKE (OQ-11)
      template: ubuntu2604.pkr.hcl
      support_ends: 2031-05-31      # standard security maintenance, main only
      enabled: false                # until UBI-GATES passes on the homelab
      fleet_agent_since: "0.2.0"    # the first release whose installer accepts Ubuntu 26.04 (fleet-security #381)
  ```
  Each key must match `^[a-z][a-z0-9]{1,15}$`, and its template must exist in `images/`. Version prefixes are the keys.
- **`images.family` column**, not null, with a check constraint against the known keys. The migration sets `debian13` on every existing row. `debian_version` becomes `os_version` (the point release: `13.2.0` or `26.04.1`), kept in place under a rename migration.
- **`instances.family` column**, nullable. The migration sets `debian13` on the six existing instances (OQ-5). A request sets it; a plan sets it from the instance file's image (the image row's family). Nothing guesses it: an instance imported later by hand with no image row stays null ("Unknown") until the owner sets its family on the instance page.
- **`Image` per family:**
  - `next_version(family)`;
  - `default(family)`;
  - `build!(family:)`, under the `images.build` advisory lock (which only guards queueing): it refuses a second build of the same family and queues one for another family. One build at a time comes from `limits_concurrency to: 1, key: "image_build"` on `Runs::ImageBuildJob`, with a duration longer than a build plus its test boot, because the `runs` queue has three threads;
  - `last_built_at(family)`;
  - `retirable` per family, with today's rule: a family's default, its newest build, anything in use and anything younger than `image_retention_weeks` are kept.
- **`ImageBuildJob`** takes `image: <family>` (a choice from the enabled families). Its per-distribution parts (the ISO lookup, the Packer variables, the facts) go through a small strategy per `os`; UBI-TEMPLATE adds Ubuntu's.
- **The Sunday schedule** runs `ImageBuildsJob`, which queues a build for each enabled family in the file's order. A family that is still building from last week waits for that build; it never gets two builds queued.
- **Alerts:** `image_overdue.<family>`, and a build failure names its family.
- **`VmRequest`, the resize and the instance file** take the guest ID from the instance's family, not a constant. A resize keeps the family.

## Edge cases

- **`console.yml`'s `default_image`** (from before the first promotion) applies to `debian13` only, and so is not offered for Ubuntu.
- **Disabling a family** stops its builds and new requests. Its images and VMs are untouched and still shown. Re-enabling it needs no data change.
- **Removing a family from the file** while images or instances reference it is refused at boot, with the reason. Retire them first.
- **A promoted image whose family has since been disabled** stays the default for that family, and isn't offered.
- **Two families sharing a guest ID** can't be told apart by the plan's backfill, so those instances stay "Unknown" until a request or rebuild records them.
- **Version collisions:** prefixes are the family keys, so two families never produce the same version.
- **Weekly queueing:**
  - The global lock means Ubuntu's build starts when Debian's ends, so the worker's stop timeout and the build's timeout must cover both (record the timings in UBI-ACCEPT).
  - A deploy pauses runs, as today.
  - A Build now while the schedule's builds are queued adds nothing if that family is already queued.
- **Concurrency with the test boot:** each build's test VM is named after its version, so two families' VMs never collide.

## Test notes

Specs cover:
- promotion and default per family;
- retention keeping each family's two;
- the schedule queueing one per enabled family and none twice;
- the backfill migration on existing rows;
- the boot check refusing a bad file or a removed family that is in use;
- the guest ID per family in the generated instance file.
