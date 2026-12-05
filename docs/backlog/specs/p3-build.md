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
  - Versions are `debian13-<ISO year>-w<ISO week>`; a second build in one week becomes `-2`, a third `-3`.
- **The schedule.**
  - `ScheduledImageBuildJob` runs every Sunday at 03:00 UTC (`config/recurring.yml`). Build now on Images starts the same build.
  - Both skip a start while a build is queued or running.
  - A week with no image built (missed, failed or never run) raises the "Images: none built since …" alert after eight days (`Alerts::CheckJob`). Before the first build, the eight days count from the console's first run.
- **The ISO checksum** is read from Debian's `SHA256SUMS` (current release, netinst line) before the build and passed as `iso_checksum`. Packer checks the downloaded ISO before uploading it.
  - A mismatch fails the run as `check_failed`, with "the ISO's SHA-256 didn't match Debian's SHA256SUMS: the build stopped before installing anything".
  - The partial output is removed, and Packer removes the build VM.
  - `SHA256SUMS` is trusted through HTTPS to cdimage.debian.org. Checking its signature (`SHA256SUMS.sign`, Debian's CD signing key) is a follow-up.
- **What's recorded** (an `Image` row, shown on the image's page with a link to the run's log):
  - the version;
  - the Debian release;
  - the ISO's URL and SHA-256;
  - the commit of `images/`;
  - the OVA's path and SHA-256, recomputed and compared with the file Packer wrote;
  - the package list (`dpkg-query`, downloaded from the build VM before `generalize.sh`);
  - the fleet agent release from `tf-config/shared.tfvars` (`fleet_agent_version`).
- **Credentials.**
  - The vSphere password and a fresh per-build password for the build user go to Packer as `PKR_VAR_*`, masked in the log, never on the command line or stored.
  - The host's certificate is checked against the integration's pin (`insecure_connection = false`).
  - A committed `images/*.auto.pkrvars.hcl` fails the build: it would outrank the environment.
- **The preseed.**
  - The build VM fetches it from Packer's HTTP server in the worker. `IMAGE_BUILD_HTTP` (a GitHub environment variable) names the console host's LAN address and a port of 1024 or above.
  - The worker publishes that port on that address alone (`config/deploy.yml`); without the variable it publishes nothing, and builds fail saying why.
- **Elsewhere.** Overview's "Newest image" tile shows the newest built image and its age, and `/health` reports `newest_image.age_days`.
- **Template changes** (`images/debian13.pkr.hcl`) are all optional variables, so a hand build with `build.sh` works as before: `iso_checksum`, `output_root`, `insecure_connection`, `http_ip` and `http_port`. Also:
  - the package list is taken before `generalize.sh`;
  - `sha256sum` is used where `shasum` is missing (the worker's image).
- **Not here.** Hardening (P3-HARDEN), the scan and test boot (P3-GATES), and promotion and retiring old OVAs (P3-PROMOTE) come next. Until P3-PROMOTE, OVAs stay on the volume, and Request a VM still uses `default_image` from `console.yml`.
