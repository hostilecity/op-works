# UBI-FLEET: keep op-works' images and fleet-cmdb's baseline in step

Implementation details for the GitHub issue with this key. Requirements: FR-8.6, FR-8.4, AC-8.3. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md) section 7. fleet-cmdb: [ADR 0036](https://github.com/hostilecity/fleet-cmdb/blob/main/docs/decisions/0036-ubuntu-2604-lts.md) decisions 13, 14 and 16.

## Status of fleet-cmdb's work (2026-12-07)

| fleet-cmdb | What | Status |
|---|---|---|
| ADR 0036 | Ubuntu 26.04 support and the op-works baseline B1–B10 | Accepted |
| #379 UB-SPIKE | Measurements and fixtures on a real host | Open; waits for our UBI-SPIKE host |
| #380 UB-PROFILE | The `ubuntu-26.04` profile | Open |
| #381 UB-AGENT-INSTALL | The installer's preflight accepts Ubuntu 26.04 | Open; **gates enrollment here** |
| #387, #388 | Evidence and deviations | Open |
| #393 UB-ACCEPT | Acceptance on an op-works image | Open; waits for our UBI-GATES image |
| #404 UB-HANDOFF | The op-works image hand-off doc | Open; fed by this issue |

## Scope

- **Enrollment gate.** `fleet_agent_since` for `ubuntu2604` stays `null` until fleet-cmdb releases an agent whose installer accepts Ubuntu 26.04 (#381). Then it is set to that version in a pull request linking the release, and the pinned agent version (`FLEET_AGENT_VERSION`) is raised to at least that.
- **Paired baseline pull requests (decision 14).** A CI check on pull requests touching `images/`: the body must have a line `fleet-cmdb baseline: <link to a fleet-cmdb pull request>` or `fleet-cmdb baseline: none (<reason>)`. The check only reads the pull request's body (it runs on GitHub's runners, never the self-hosted runner).
- **`images/baselines/<family>.yml`** (UBI-GATES) records the fleet-cmdb file and commit it was compared with. A weekly job (on GitHub's runners) fetches fleet-cmdb's file from its public repository and opens an issue here if it changed since.
- **Hand-off.** UBI-SPIKE's findings go to fleet #379 and #404 as comments; the Ubuntu image's first promoted version goes to #393 for its acceptance run.

## Edge cases

- **The agent release lags.** Ubuntu VMs can be created without enrollment; the request form says why (UBI-REQUEST). When `fleet_agent_since` is set later, existing Ubuntu VMs can enroll through the instance page's existing "Enroll" action.
- **A baseline change in fleet-cmdb** that our image doesn't meet. The weekly job's issue blocks promotion of Ubuntu images until the image or fleet-cmdb's file is fixed (the baseline gate fails meanwhile).
- **In-place upgrades are off-profile (decision 16).** The image sets `Prompt=never`, and the console never offers a release upgrade; moving to a later release means a new VM.
- **fleet-cmdb's repository is unreachable.** The weekly job fails visibly; nothing in op-works' builds depends on reaching it.

## Test notes

- The CI check's tests: a body with a link, with `none (reason)`, with `none` and no reason (fails), with nothing (fails), and a pull request not touching `images/` (skipped).
- A spec that `fleet_agent_since: null` disables enrollment for the family.
