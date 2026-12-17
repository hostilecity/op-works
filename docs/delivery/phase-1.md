# Phase 1 delivery note: the read-only console

**Status (2026-12-04):** built, reviewed and tested; **acceptance on the console VM is pending its first deploy.** Every Phase 1 issue is merged, and each pull request had an independent review whose findings were fixed. The parts of AC-1.1 to AC-1.4 that automated tests can prove are recorded below with their specs. The parts only the running console can prove have a checklist, with a blank "Result" for each step. Phase 1 is accepted, and Phase 2 can start, once those are filled in.

Issue: [#27](https://github.com/hostilecity/op-works/issues/27) (P1-ACCEPT). Requirements: [AC-1.1 to AC-1.4, NFR-5](../requirements.md).

## What was built

| Issue | What | Pull requests |
|---|---|---|
| P1-APP (FR-1.1) | The Rails app, the approved layout, CI at 100% line coverage, Brakeman and RuboCop | #62, #68 |
| P1-ACCESS (FR-S.3, FR-S.2) | Google sign-in with an allowlist, TOTP for approvals, recovery codes | #66, #67 |
| P1-AUDIT (FR-S.4) | An append-only audit log, with a read-only page under Activity | #69, #70 |
| P1-RUNS (FR-S.1) | Runs, the worker and live logs | #71 |
| P1-INTEGRATIONS (FR-S.5) | Integrations whose credentials only the worker can open, and connection tests | #72, #73 |
| P1-DEPLOY (FR-1.1) | Kamal deploys of web and worker that never interrupt a running apply | #64, #74 |
| P1-IMPORT (FR-1.2) | The six VMs imported as instances, from a real read-only plan job | #75, #76 |
| P1-DRIFT (FR-1.2) | Drift between git, state and vSphere, refreshed hourly, with an instance page | #78, #79 |
| P1-AGENTS (FR-1.3) | Whether each instance has the fleet agent, with links into fleet-cmdb | #80, #81 |
| P1-OVERVIEW (FR-1.4, FR-S.6) | Overview, and Activity's runs filtered by type, instance and state | #82, #83 |

The console changes nothing in Phase 1. It only runs read-only plans, connection tests and service checks, and the worker accepts only those job types while deploys pause everything else.

## Acceptance criteria

### AC-1.1: the six VMs appear with real size, address and DNS name, and the plan after import shows no changes

**Proven by tests:**
- `spec/services/runs/terraform_plan_spec.rb` reads instances from a plan's JSON:
  - size from vSphere;
  - IP address and DNS name from the VM and its Cloudflare record;
  - in git, in state, and the planned action.
- `spec/services/runs/instance_sync_spec.rb` records them, gives the OS to the six imported VMs only, and keeps protection.
- `spec/jobs/plan_job_spec.rb` runs the plan job against a stand-in git and Terraform:
  - clone with the token in the environment only;
  - `init` under a lock, then `plan -lock=false -detailed-exitcode`;
  - committed values refused for credential-bound variables;
  - workspaces removed.

**On the console VM:**

| Step | Result |
|---|---|
| Settings → Integrations: GitHub, vSphere (with the ESXi certificate pinned) and Cloudflare each pass their connection test | |
| Instances → Refresh: one plan per project succeeds; each run's log shows `No changes.` | |
| Instances lists fleet, sandbox, security, shadetree, stg-shadetree and lb with the CPUs, memory and disk vSphere reports, their IPv4 and DNS names, and "Debian 13" | |
| No instance shows Drifted, Not created yet or Not in git | |

The plan can only show no changes after the owner actions under "Before acceptance" are done: plain tfvars committed (ADR 0012) and the lock files committed.

### AC-1.2: a memory change made by hand in vSphere shows as drifted within one refresh

**Proven by tests:**
- `spec/services/runs/drift_spec.rb` takes a realistic plan for a hand change: `resource_drift` from 4 GB to 6 GB, plus the update that would put it back. It shows exactly one row, "Changed in vSphere, outside Terraform: Memory 4 GB → 6 GB" (review R79-1). It also covers:
  - replacements;
  - resources deleted by hand;
  - values marked sensitive (never stored);
  - `ignore_changes` on `extra_config`.
- `spec/jobs/refresh_plans_job_spec.rb` plans every project hourly, as the system, skipping any project already planning. `spec/services/runs/refresh_plans_concurrency_spec.rb` proves the hourly job and a Refresh can't both start a plan.
- `spec/requests/instances_spec.rb` covers the drifted chip and count on Instances, and the instance page's two kinds of drift.

**On the console VM:**

| Step | Result |
|---|---|
| In the ESXi host client, power off sandbox, set its memory 1 GB higher, power it on | |
| Instances → Refresh (or wait for the hourly plan at minute 7) | |
| sandbox shows **drifted**, and its page lists "Memory" under "Changed in vSphere, outside Terraform" with the plan that saw it | |
| The plan's log shows it changed nothing: no apply ran, and state is unchanged (`terraform state pull` serial is the same before and after) | |
| Put the memory back by hand and refresh: sandbox is in step again | |

### AC-1.3: the web container's environment holds no provider credential

**Proven by tests** (this criterion is defined as a spec, and it passes):
- `spec/config/deploy_spec.rb` renders `config/deploy.yml` with Kamal:
  - The web role may hold only the keys on a reviewed list.
  - Neither role holds a provider credential.
  - The private key that opens the sealed credentials is in the worker's environment only.
  - The web role holds only the public key.
- `spec/services/credential_box_spec.rb` checks that a credential sealed by web opens only with the worker's key, and only for the destination it was sealed for (the server and certificate pin, or the URL).

**On the console VM** (confirms the deployed containers match):

| Step | Result |
|---|---|
| `kamal app exec --roles web 'env'` lists no `CREDENTIALS_PRIVATE_KEY` and no provider token or password (run on the deploy host; don't paste the output anywhere) | |

### AC-1.4: each existing VM shows its fleet-cmdb state, and a sign-in by an address not on the allowlist is refused

**Proven by tests:**
- `spec/requests/sessions_spec.rb` refuses, with one message and no record created: an email not on the allowlist, an email Google hasn't verified, an ID token for another account, and a response without one. It matches the allowlist case-insensitively, and signs an operator out once they leave it.
- `spec/requests/instances_spec.rb` checks the Agent column and card:
  - "With agent", as each instance file declares (`fleet_agent = true`);
  - a link to find the host in fleet-cmdb;
  - fleet-cmdb's install guide for a VM without the agent;
  - no install commands.

**Met in part. A decision for the owner:** the console shows what git declares about each VM's agent, and links to that host in fleet-cmdb. It can't show fleet-cmdb's *live* state yet (enrolled, last check-in, health), because fleet-cmdb has no operator API for the console to read. FLEET-API is the fleet-cmdb change that would add one. Either:
- accept AC-1.4 as "declared state, with a link to the live state in fleet-cmdb", and move live state to FLEET-API with an ADR; or
- keep AC-1.4 open until FLEET-API ships.

**On the console VM:**

| Step | Result |
|---|---|
| Sign in with an address not on the allowlist: refused with "That Google account is not allowed to sign in.", and `[sign_in] refused` in `kamal app logs --roles web` | |
| Each of the six VMs shows "With agent", and "Find … in fleet-cmdb" opens fleet-cmdb's list filtered to that host (needs the fleet-cmdb integration's public dashboard address) | |

## NFR-5: pages load in under a second at homelab scale

**Measured locally, 2026-12-04.** Server time per request: the median and the slowest of 20, after 3 warm-up requests. The data:
- 50 instances (a seventh of them drifted);
- 500 runs over 30 days;
- one run with 2,000 log lines;
- the test environment (no caching), on 2 vCPUs (Xeon, 2.1 GHz).

| Page | Median (ms) | Slowest (ms) |
|---|---:|---:|
| Overview | 14 | 20 |
| Instances | 23 | 32 |
| An instance | 13 | 17 |
| Activity: runs | 20 | 26 |
| Activity: filtered by type, state and instance | 21 | 26 |
| Activity: an older page | 28 | 34 |
| A run with 2,000 log lines | 68 | 82 |
| Audit log | 10 | 13 |
| Settings → Integrations | 11 | 14 |

Every page is at least ten times under the limit. The slowest is a run's page, which renders its log tail (at most 2,000 lines, review R71-12).

**On the console VM, at the current fleet size:**

| Step | Result |
|---|---|
| Open each page above twice. In `kamal app logs --roles web`, read each request's `Completed 200 OK in … ms`, and record the browser's load time from its developer tools | |

The other half of NFR-5, a plan for one generated file in under two minutes, belongs to Phase 2. For reference, each plan's Took column on Activity gives today's time for a whole project.

## Left out, and known limits

- **Changes.** Phase 1 changes nothing: no VM requests, resizes, retirements or applies (Phase 2).
- **Images, services and backups.** Their areas are empty states naming the phase that fills them (Phases 3 to 5).
- **Fleet health and capacity on Overview** wait for FLEET-API and Phase 2 (see AC-1.4).
- **How drift is found.** It comes from a normal plan, not `-refresh-only`, so merged-but-unapplied changes show too. A plan never writes state, and the console has no apply in Phase 1.
- **The fleet-cmdb host link** searches by the instance's name, which matches part of a name or hostname. The six imported VMs' hostnames are assumed to contain their instance names.
- **Spike and console VMs** declare `fleet_agent = true`. A VM recreated without a token must change that literal, and the token variables say so.

## Before acceptance: owner actions

1. **Fill in the `console` environment** in GitHub, following `console/README.md` → Deploy, and restrict it to deploys from main. Every merge to main currently fails the Deploy job at "Check the deploy settings" (`DEPLOY_HOST` is unset).
2. **First deploy:** Run workflow with "skip pause". Then run `bin/rails operators:allow EMAIL=…` in the web container.
3. **Commit the plain tfvars** for each project (ADR 0012), and the `.terraform.lock.hcl` files.
4. **Pin the ESXi host's certificate** in the vSphere integration.
5. **Set fleet-cmdb's public dashboard address** in Settings → Integrations → fleet-cmdb (owner, 2026-12-17: it was `fleet_cmdb_dashboard_url` in `console/config/console.yml`), and confirm that the six imported VMs' hostnames in fleet-cmdb contain their instance names.
6. **Decide AC-1.4** (above).
7. **Run the checklists above** and fill in each Result. Then tick #27 and close it.
