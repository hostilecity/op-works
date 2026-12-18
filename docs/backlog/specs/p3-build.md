# P3-BUILD: scheduled weekly image build

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-3.1).

## Context

[ADR 0005](../../decisions/0005-weekly-image-from-iso.md). Screen: [Images](../../mockups/console/images.html).

## Scope

- `image_build` job type running `packer build` from the current commit of `images/`.
- Default schedule Sunday 03:00; skipped weeks raise an alert.

## Acceptance criteria

- [ ] A scheduled build runs without a person and its page shows the recorded facts and log.
- [ ] A build whose ISO checksum does not match stops before installing.

## Notes from implementation

- **The job** (`Runs::ImageBuildJob`):
  - It clones main and runs `packer init` and `packer build -on-error=cleanup` in `images/` on the worker.
  - It keeps the plugins and the ISO cache on the worker's volume, and the OVA under `/rails/storage/images/<version>/`.
  - Only one build runs at a time.
  - Versions are `debian13-<ISO year>-w<ISO week>`, named for the week the build starts, so Sunday's build counts as the following Monday's week. The scheduled build is each week's first; a second build in one week becomes `-2`, a third `-3` (review R93-11).
  - The job checks for 8 GB free on the volume before starting, and empties Packer's ISO cache when a new point release arrives (R93-7).
- **The schedule.**
  - `ScheduledImageBuildJob` runs every Sunday at 03:00 UTC (`config/recurring.yml`). Build now on Images starts the same build.
  - Both skip a start while a build is queued or running.
  - A week with no image built (missed or failed) raises the "Images: none built since …" alert after eight days (`Alerts::CheckJob`). Before any image is built, the eight days count from the first build started; nothing alerts before that, so deploying this doesn't alert ahead of the first Sunday (R93-6).
- **The ISO checksum** is read from Debian's `SHA256SUMS` (current release, netinst line) before the build and passed as `iso_checksum`. Packer checks the downloaded ISO before uploading it.
  - A mismatch fails the run as `check_failed`, with "the ISO's SHA-256 didn't match Debian's SHA256SUMS: the build stopped before installing anything". It counts only when Packer's own line says so and nothing was provisioned, so output from the guest can't pass for it (R93-5).
  - The partial output is removed, and Packer removes the build VM.
  - `SHA256SUMS` is trusted through HTTPS to cdimage.debian.org. Checking its signature (`SHA256SUMS.sign`, Debian's CD signing key) is a follow-up.
- **What's recorded** (an `Image` row, shown on the image's page with a link to the run's log):
  - the version;
  - the Debian release;
  - the ISO's URL and SHA-256;
  - the commit of `images/`;
  - the OVA's path and SHA-256, recomputed and compared with the file Packer wrote;
  - the package list (installed packages only, sorted, downloaded from the build VM before `generalize.sh`, R93-10);
  - the fleet agent release from `tf-config/generated/fleet_agent.tfvars` (`fleet_agent_version`, ADR 0013). *(Owner, 2026-12-17: the file is gone; the build reads the latest release fleet-cmdb serves when it starts, its test boot verifies that one, and it records it.)*
- **Credentials.**
  - The vSphere password and a fresh per-build password for the build user go to Packer as `PKR_VAR_*`, masked in the log, never on the command line or stored.
  - The host's certificate is checked against the integration's pin (`insecure_connection = false`).
  - A committed `images/*.auto.pkrvars.hcl` fails the build: it would outrank the environment.
- **The preseed** (review R93-1, R93-3).
  - The build VM fetches it from the `preseed` Kamal accessory: busybox httpd, read-only, as nobody, serving only the `console_preseed` volume on `IMAGE_BUILD_HTTP`. That variable must be a private (RFC 1918) address of the console host and a port of 1024 or above.
  - The worker publishes no port. Kamal starts a new worker before stopping the old one, so a worker port would clash on every deploy.
  - For each build, the worker renders the preseed from `images/http/preseed.cfg.pkrtpl` at the commit, onto that volume under a random name, and removes it when the build ends. The template takes only `build_password_hash`, a SHA-512 crypt hash; the plain password never leaves the worker. Hand builds put a `bcrypt` hash in the preseed too.
  - Without the variable there is no accessory, and builds fail saying why. The owner starts the accessory once with `kamal accessory boot preseed`.
- **A stopped worker** (killed mid-build). Its run's recovery fails the Image. At start, the worker removes image folders no built Image owns, and preseeds no running build serves (`ImageBuildJob.sweep!`). A build VM left on the host is deleted by hand (images/README.md) (R93-4).
- **The OVA's SHA-256** is computed in 64 MB chunks, with a heartbeat between them, so a slow disk doesn't get the run ended as interrupted (R93-8).
- **Infra CI** also runs a full `packer validate` with dummy values, as a hand build and as the worker sets it (R93-12).
- **Elsewhere.** Overview's "Newest image" tile shows the newest built image and its age, and `/health` reports `newest_image.age_days`.
- **Template changes** (`images/debian13.pkr.hcl`) are all optional variables, so a hand build with `build.sh` works as before: `iso_checksum`, `output_root`, `insecure_connection`, `preseed_url` and (added later, for passwordless sudo) `admin_user`. Also:
  - paths that shell steps use are absolute (`abspath(path.root)`), because `path.root` is `.` and the post-processor changes directory (R93-2);
  - the package list is taken before `generalize.sh`;
  - `sha256sum` is used where `shasum` is missing (the worker's image).
- **Not here.** Hardening (P3-HARDEN), the scan and test boot (P3-GATES), and promotion and retiring old OVAs (P3-PROMOTE) come next. P3-PROMOTE then makes a build the default for requests and deletes old OVAs no instance uses.
