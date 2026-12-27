# UBI-FLEET: keep op-works' images and fleet-cmdb's baseline in step

Implementation details for the GitHub issue with this key. Requirements: FR-8.2, FR-8.6. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md) section 7. fleet-cmdb: [ADR 0036](https://github.com/hostilecity/fleet-cmdb/blob/main/docs/decisions/0036-ubuntu-2604-lts.md) decisions 13, 14 and 16.

## Status of fleet-cmdb's work (2026-12-27)

| fleet-cmdb | What | Status |
|---|---|---|
| ADR 0036 | Ubuntu 26.04 support and the op-works baseline B1–B10 | Accepted |
| #379 UB-SPIKE | Measurements and fixtures on a real host | Open; waits for our UBI-SPIKE host |
| #380 UB-PROFILE | The `ubuntu-26.04` profile | Closed 2026-12-12 |
| #381 UB-AGENT-INSTALL | The installer's preflight accepts Ubuntu 26.04 | Closed 2026-12-12; released in [0.2.0](https://github.com/hostilecity/fleet-security/releases/tag/agent-v0.2.0) on 2026-12-22 |
| #387, #388 | Evidence and deviations | Closed 2026-12-22 |
| #393 UB-ACCEPT | Acceptance on an op-works image | Open; waits for our UBI-GATES image |
| #404 UB-HANDOFF | The op-works image hand-off doc | Closed 2026-12-25 |

## Scope

- **Enrollment gate.** `fleet_agent_since` for `ubuntu2604` is `0.2.0`, the first agent release whose installer accepts Ubuntu 26.04 (fleet-cmdb #381; set 2026-12-27). Before it was set, no release was offered there. No release is pinned (owner, 2026-12-17): the release is chosen when the agent is installed, and the family gate filters what the install offers to the releases fleet-cmdb serves that are no older than `fleet_agent_since` (ADR 0008 and 0020 as amended).
- **Paired baseline pull requests (decision 14).** A CI check on pull requests touching `images/`, `ansible/roles/` (roles add vendor apt sources, B3) or `config/image_families.yml`, run on `pull_request` types `opened`, `edited` and `synchronize` so fixing the body re-runs it: the body must have a line `fleet-cmdb baseline: <link to a fleet-cmdb pull request>` or `fleet-cmdb baseline: none (<reason>)`. The check only reads the pull request's body (it runs on GitHub's runners, never the self-hosted runner).
- **`images/baselines/<family>.yml`** (UBI-GATES) records the fleet-cmdb file and commit it was compared with. A weekly job (on GitHub's runners) fetches fleet-cmdb's file from its public repository and opens an issue here if it changed since.
- **Hand-off.** UBI-SPIKE's findings go to fleet #379 and #404 as comments, including two facts fleet-cmdb's ADR 0036 doesn't assume: the firewall is nftables with `ufw` purged (its section 7 expects `ufw` usually), and time is chrony with NTS. The Ubuntu image's first promoted version goes to #393 for its acceptance run.

## Edge cases

- **The agent release lags** (a later family; Ubuntu 26.04's is out). VMs can be created without enrollment; the request form says why (UBI-REQUEST). The agent is installed only by cloud-init at first boot, so when `fleet_agent_since` is set later, existing VMs enroll by fleet-cmdb's own install guide (the instance page links it, as for "No agent" today). A console action to enroll a running VM is out of scope here.
- **A baseline change in fleet-cmdb** that our image doesn't meet. The weekly job opens an issue labelled `baseline-sync` naming the family. While one is open for a family, promoting that family's builds is refused with a link to the issue; it closes when `images/baselines/<family>.yml` and the image are updated. The gate itself checks only the local copy, so it can't notice the change.
- **In-place upgrades are off-profile (decision 16).** The image sets `Prompt=never`, and the console never offers a release upgrade; moving to a later release means a new VM.
- **fleet-cmdb's repository is unreachable.** The weekly job fails visibly; nothing in op-works' builds depends on reaching it.

## Test notes

- The CI check's tests: a body with a link, with `none (reason)`, with `none` and no reason (fails), with nothing (fails), a change under `ansible/roles/` (checked), and a pull request touching none of the paths (skipped).
- A spec that an open `baseline-sync` issue for a family refuses promotion.
- A spec that an empty `fleet_agent_since` disables enrollment for the family.
