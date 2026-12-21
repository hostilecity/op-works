# Homelab Cloud: VM and Image Factory Proposal

Proposed 2026-11-22. Status: **awaiting owner review.** This is the narrative behind the scope. The binding product requirements are in [`requirements.md`](requirements.md), the decisions in [`decisions/`](decisions/README.md), the screens in [`mockups/`](mockups/README.md) and the build plan in [`backlog/`](backlog/README.md).

> **Scope update, 2026-11-22.** The console manages VMs (Terraform), services (Ansible) and hardened images (Packer), with backups and agent enrollment for those VMs. Applications, their deploys, secrets and repositories are out of scope; the console is deployed the way Shadetree and fleet-cmdb are. VMs are grouped into **projects** (homealert, fleet, shadetree, platform), each its own Terraform root and state, and Shadetree's SES and email config moves to the Shadetree repository ([ADR 0010](decisions/0010-one-terraform-root-per-project.md), FR-S.7, FR-0.4, FR-0.5). Where this document says otherwise, `requirements.md` wins.

> **Scope update, 2026-12-06.** The console shows no compliance scores or vulnerability counts and has no scan gate: hardening and vulnerability results stay in fleet-cmdb, and the console shows each instance's agent install status with a link to its host there (FR-3.2, #109). Where this document describes a Scan stage, scores or a minimum-score gate, that is superseded.

## Summary

Build a Rails console inside op-works that turns today's manual steps into a self-service pipeline: a hardened image rebuilt every week, VMs requested through a form that becomes a reviewed Terraform change, services installed from a catalog of Ansible roles, backup policies with an offsite copy, and fleet agents enrolled on first boot.

Git stays the source of truth. The console writes to op-works, runs the tools you already use (Terraform, Packer, Ansible) through a worker on the LAN, and shows desired state, actual state and drift in one place, laid out like a small cloud console.

Decisions needed from you:

1. **Git is the source of truth.** The console opens pull requests against op-works and never edits Terraform state itself. Recommended. ([ADR 0001](decisions/0001-git-is-the-source-of-truth.md))
2. **Image base is Debian 13**, rebuilt from the ISO every week. Recommended. ([ADR 0005](decisions/0005-weekly-image-from-iso.md))
3. **The worker runs as its own container**, apart from the web app, because it holds the vSphere, Cloudflare and backup credentials. Recommended. ([ADR 0003](decisions/0003-web-and-worker-split.md))
4. **fleet-cmdb gets a small operator API** (pre-register a host, read CIS results). Unattended agent enrollment and the image gates both need it. ([ADR 0008](decisions/0008-agent-enrollment-through-fleet-cmdb.md))
5. **Offsite backup target**: Backblaze B2 or Amazon S3 (see Backups). ([ADR 0007](decisions/0007-backups-with-restic.md))

## Goals and non-goals

The first version succeeds when a new VM goes from request to a running, hardened, backed-up host without anyone opening a shell.

**Goals**

- A new image every week, with a visible record of what is in it and whether it passed its checks.
- Request, resize and retire VMs from a form. A disk grows by changing one number, and the guest grows its own filesystem (the problem behind the disk-resize runbook).
- Install services (Docker, Postgres and later ones) from a catalog, per VM, with the same inputs every time.
- Backup policies per VM, a restore test that runs on schedule, and an immutable offsite copy.
- Every change is a commit that can be reviewed and reverted.
- It looks and behaves like a small cloud: named resources, sizes, tags, quotas, an activity log.

**Non-goals for now**

- Other users, billing or multi-tenancy. This is one operator's cloud.
- Kubernetes, autoscaling or live migration.
- A generic multi-cloud layer. vSphere first, behind one provider interface so a second backend could be added later.
- Replacing fleet-cmdb. The console enrolls agents and reads fleet-cmdb; inventory, CIS evaluation and agent updates stay there.
- Replacing app deploys. Each app keeps its own GitHub Actions deploy, and Cloudflare Tunnel and Access stay as they are.

## What exists today

The pieces are mostly there; what is missing is the layer that connects them.

| Area | Today | Consequence for the console |
| --- | --- | --- |
| op-works Terraform | Six VM resources (security, fleet, sandbox, shadetree, stg-shadetree, loadbalancer) copied by hand with the same CPU, memory and disk literals. One Cloudflare A record per VM, named `<vm>-vm`, in the hostilecity.net zone. State in a GCS bucket. The same root also holds the SES and Cloudflare email config. | Replace the copies with one `vm` module and generate one small file per instance. The console owns only those generated files and leaves hand-written ones (email, SES) alone. |
| op-works images | Manual: install Debian from the ISO, export an OVF, convert to OVA with ovftool, deploy with `ovf_deploy`. Debian's default layout puts swap after root, which blocks growing the disk. VMs declare `debian11_64Guest`. | Packer replaces steps 1 to 6 of the README. The partition layout is fixed once, in the image. Confirm the real OS on the VMs: Debian 11 security support ended on 31 August 2026. |
| op-works Ansible | Static inventory with a group per app, `group_vars` per environment, one playbook, two task files (Docker, Postgres container). Passwords are passed as environment variables at run time. | Each task file becomes a catalog service with a closed parameter schema. The inventory is generated from the console's instances. |
| fleet-cmdb agents | Rust agent. Install by dashboard approval, or by a one-time pre-registration token (24 hours) from a cloud-init snippet. Debian 13 on x86_64 only. The server has no operator API for pre-registration today; only the dashboard issues tokens. VMs cloned from a template share the template's machine ID. | The image must clear its machine ID. fleet-cmdb needs an operator API so the console can pre-register a host and hand the token to first boot. |
| fleet-cmdb CIS rules | Rules are written in your own words and called "CIS-aligned", never "compliant" (fleet-cmdb ADR 0010), because of CIS's licence terms. | The image's hardening role and its pass/fail gate follow the same rule: own wording, CIS section numbers only as references. |
| fleet-cmdb and Shadetree stack | Rails 8.1 on PostgreSQL with Solid Queue, Solid Cache and Solid Cable, Hotwire, deployed as one container by GitHub Actions on a self-hosted runner. Docs-first: requirements, ADRs and static HTML mockups approved before views are built. | The console uses the same stack and the same workflow, so you run one pattern for all three apps. |
| Backups | fleet-cmdb and Shadetree each take nightly dumps to an off-machine mount and run a restore drill. fleet-cmdb's `/health` turns unhealthy if backups stop. | The console generalises this into policies per VM and adds the offsite copy. The restore drill idea carries over. |

## Product shape: a small cloud console

The console has six areas, each named after the cloud concept it copies, so the layout is familiar from the first visit. Every area shows desired state (what git says), actual state (what vSphere or the VM reports) and any drift between them.

| Area | Cloud analogue | What you do there | Source of truth |
| --- | --- | --- | --- |
| Instances | EC2, Compute Engine | Request, resize, stop and retire a VM. See its image, services, backups, agent and DNS name. | Generated Terraform in op-works |
| Images | AMIs, image builder | Browse the weekly builds. See packages, scan score and test result. Promote or retire a build. | Image catalog in the console database, plus vSphere templates |
| Services | Marketplace, Systems Manager | Install Docker, Postgres and later services on a VM from a validated form. See drift. | Ansible roles in op-works, plus per-instance inputs |
| Backups | AWS Backup | Policies, run history, restore tests, offsite targets. | Policies in the console database, restic repositories |
| Agents | Fleet agent, SSM agent | Enrollment state of every VM, with a link to its page in fleet-cmdb. | fleet-cmdb |
| Activity | CloudTrail | Every plan, apply, build and approval, with its log and who or what started it. | Console database, append-only |

Integrations (GitHub, vSphere, Cloudflare, the GCS state bucket, backup providers) live under Settings. Each shows connection status and the age of its credential.

Four rules shape every screen:

- **Everything is a run.** A request, resize or service install creates a run with a plan preview, an approval and a live log. Nothing changes without one.
- **Sizes, not sliders.** Instances pick from a small size catalog (for example S, M and L) with a custom option, and the form shows the host's remaining capacity before it accepts the request.
- **Safe by default.** Retiring a VM or deleting a backup means typing the resource's name. The form refuses to shrink a disk, because vSphere cannot.
- **Names follow today's pattern.** An instance called `stg-shadetree` keeps the DNS name `stg-shadetree-vm.hostilecity.net`, so nothing that exists is renamed.

## Architecture

```mermaid
flowchart LR
  op[Operator<br/>browser via Cloudflare Access] --> web[Console web<br/>Rails, Hotwire<br/>PostgreSQL, job queue]
  web -- API --> fleet[fleet-cmdb<br/>inventory, CIS, agents<br/>operator API, new]
  web -- jobs --> worker[[Worker<br/>Terraform, Packer, Ansible<br/>holds the credentials]]
  worker -- SSH --> vms[VMs<br/>hardened image<br/>fleet agent, backup agent]
  vms -- agent reports --> fleet
  worker --> gh[GitHub<br/>pull requests]
  worker --> state[State bucket<br/>Terraform state]
  worker --> cf[Cloudflare<br/>DNS, tunnel]
  worker --> vs[vSphere<br/>VMs, templates]
  vs -- hosts --> vms
  vms -- restic --> bk[Backups<br/>local, B2 or S3]
  worker -- prune --> bk
```

Browsers reach the console through Cloudflare Access. The console queues jobs, and only the worker, on the LAN, holds provider credentials and reaches the VMs. VMs report to fleet-cmdb and send their backups out themselves. The worker also prunes backups, with a key the VMs do not have.

## Weekly image factory

```mermaid
flowchart LR
  s[Schedule<br/>every week or on demand] --> b[Build<br/>Packer from ISO<br/>Debian 13]
  b --> h[Harden<br/>CIS-aligned role<br/>clear machine ID]
  h --> sc[Scan<br/>hardening score<br/>known CVEs]
  sc --> t[Test boot<br/>disk grows<br/>agent enrolls]
  t --> g{Gates green?}
  g -- yes --> c[Candidate<br/>awaiting approval] --> a[Approve<br/>you, in the console] --> p[Published<br/>old builds retire]
  g -- no --> k[Keep last good<br/>alert, read the log]
```

Each build runs left to right. A failure at any stage keeps the last approved image in service and raises an alert; an approved build becomes the default for new VMs, and older builds retire once no VM uses them.

**What a build contains.** The layout that caused the disk-resize work is fixed once, here: one root partition that is last on the disk, no swap partition (a swap file is created on first boot), and cloud-init set to grow the root filesystem to the disk size. After that, the Terraform `size` is the only number anyone changes.

**Why rebuild from the ISO every week.** A fresh build from the Debian ISO has no lineage and is fully reproducible. Packer's [vsphere-iso builder](https://developer.hashicorp.com/packer/integrations/vmware/vsphere/v1.3.0/components/builder/vsphere-iso) creates the VM through the vSphere API from an ISO, so it replaces the README's manual install, export and ovftool steps. The alternative is [vsphere-clone](https://developer.hashicorp.com/packer/integrations/vmware/vsphere/v2.0.0/components/builder/vsphere-clone), which patches the previous template. It is faster, but each build inherits the last one's leftovers. Start with full rebuilds, and measure the build time before optimising.

**Hardening and the gate.** HashiCorp's own guidance is to [build the security baseline into the image with Packer](https://developer.hashicorp.com/well-architected-framework/secure-systems/compliance-and-governance/enforce-cis-benchmarks), so every instance starts compliant. For Debian the scripts at [ovh/debian-cis](https://github.com/ovh/debian-cis) cover Debian 11 and 12, not 13, so the role is written for Debian 13 in your own words (see Security). The scan stage runs fleet-cmdb's CIS-aligned rules and package data on the test VM, and the gate is a minimum score with no new failures against the previous build.

**What is recorded per image.** Version, ISO checksum, template commit, package list, hardening score, vulnerability list and test result, so any VM's page can say exactly what it was built from.

## Requesting a VM

```mermaid
flowchart LR
  r[Request<br/>name, size, image<br/>services, backups] --> pr[Open PR<br/>generated Terraform<br/>one file per VM]
  pr --> pl[Plan<br/>terraform plan<br/>shown in the console]
  pl --> ap[Approve<br/>merge the PR<br/>second factor]
  ap --> apply[Apply<br/>merged commit only<br/>worker runs it]
  apply --> boot[First boot<br/>cloud-init<br/>host, keys, disk]
  boot --> svc[Services<br/>Ansible roles] --> ag[Agent<br/>one-time token] --> bp[Backup policy<br/>key issued] --> run[Running<br/>in inventory, DNS live]
```

The request form writes one Terraform file for the VM and opens a pull request. The console shows a plain summary made from the plan, with the plan and the changed files in Technical details (owner, 2026-12-21), and nothing is applied until you approve with a second factor. The worker applies the merged commit, never a branch. Once the VM boots, services install and the agent enrolls with a one-time token the console pre-registered, so a new VM is in inventory, DNS and backups without a manual step. Resize and retire follow the same path: a changed file, a plan to read, an approval, an apply.

## Service catalog

A service is an Ansible role with a closed list of inputs, installed on one VM at a time. This copies fleet-cmdb's rule that the server never sends a free-form command: the console picks a catalog entry and fills a schema-valid form, and it never runs text typed into a box.

Each catalog entry records its name and version, the role in op-works, typed inputs (with defaults, and which are secrets), what it depends on, a check that proves it works, and what happens on uninstall.

| Service | Built from | Inputs | Needs | Check |
| --- | --- | --- | --- | --- |
| Docker | `ansible/tasks/docker.yml` | none today | none | Docker is installed and running |
| Postgres container | `ansible/tasks/postgres-container.yml` | app user, app password (secret), list of databases | Docker | `pg_isready` succeeds and each database exists |
| Fleet agent | fleet-cmdb's unattended install | server address, enrollment token (secret) | none | Host shows Online in fleet-cmdb |
| Backup agent (new) | restic and a systemd timer | policy, targets | none | Last snapshot is newer than the policy's age limit |

How a service is applied:

1. The desired services of each instance live in git, in a small file beside its Terraform, so the pull request shows them. Secrets do not: the file names a secret, and the console injects its value at run time.
2. The worker generates the inventory from the instances and runs the role with `--limit <host>` and `--tags <service>`, the way the README runs it today. Secrets travel in the environment and are never logged.
3. Roles stay idempotent. A **Check** run uses `--check --diff` to show drift without changing anything, and **Apply** fixes it.
4. Today's per-environment `group_vars` (for example `shadetree_staging`) become instance inputs, so a staging database is a form field and not a new inventory group.

## Backups and offsite copies

Backups are policies attached to instances. A policy names what to back up, how often, where to send it and how long to keep it. The console configures and watches the jobs; it is never in the data path.

**Shape.** The common rule of thumb is [3-2-1](https://dev.to/byte-guard/the-3-2-1-backup-setup-for-self-hosters-restic-backblaze-b2-2mpb): three copies, on two kinds of storage, one of them offsite. A frequent extension is 3-2-1-1-0, adding one immutable copy and zero errors on verification. It is a guideline, not a formal standard. The console targets that shape:

1. **Local copy** on the off-machine mount each app already uses.
2. **Offsite copy** in an object-storage bucket at Backblaze B2 or Amazon S3 (any S3-compatible service works).
3. **Verified restore** on a schedule, into scratch space, with the same kind of row-count check fleet-cmdb's restore drill uses.

**What is backed up.** Application databases (the existing `pg_dump` in a throwaway container pattern), Docker volumes such as uploads, and the console's own database. Keys and secrets are backed up separately and never in the same set, as fleet-cmdb's guide already requires.

**Tool.** restic gives encrypted, deduplicated snapshots from a systemd timer on each VM, the same shape as today's timers. Encryption happens on the VM, so the provider never sees plaintext.

**Protecting the offsite copy.** If a VM is compromised, its backup credentials are too. The proposal is two keys:

- Each VM's key can write and list in the bucket but **cannot delete**. B2 application keys carry separate capabilities for this.
- Pruning old snapshots uses a separate key held only by the worker, used in a scheduled maintenance run.

B2's [Object Lock](https://www.backblaze.com/blog/what-it-teams-get-wrong-about-immutable-backups-and-object-lock/) adds a stronger guarantee: once on, it cannot be turned off, and even an administrator cannot delete a locked object before its retention ends. But restic's own prune deletes objects, and [users report friction](https://forum.restic.net/t/anyone-using-restic-with-b2-backblaze-and-object-locks/4277) combining the two, so Object Lock is a later phase, after a spike on how to prune around the lock window.

**Defaults.** The "Standard" policy copies Shadetree's current retention: nightly runs, 30 days of snapshots plus the oldest of each month for a year, and a restore test after each run. A VM's page shows **Verified 3 days ago**, and the console raises an alert when a backup or a test is overdue or failed.

**Providers.** Settings holds one connection per provider (endpoint, bucket, keys encrypted at rest). Adding one runs a connection test, writes and reads a small object, and checks that the VM key really cannot delete.

## Fleet agent enrollment

Every VM the console creates enrolls its own fleet agent on first boot, with no one at a terminal. This uses fleet-cmdb's existing unattended path, [pre-registration](https://github.com/hostilecity/fleet-cmdb/blob/main/docs/operations/install-agent.md) with a one-time token, and adds the missing piece: a way for the console to ask for that token.

1. **Request.** When a VM request is approved, the console asks fleet-cmdb to pre-register the host (name and hostname) and receives a single-use token that is valid for 24 hours.
2. **Delivery.** The token goes to the VM through its first-boot data (cloud-init user data set by Terraform), never through git, a command line or a log.
3. **Install.** First boot runs the same verified steps as fleet-cmdb's cloud-init snippet: download the agent, check the release signature with the repository's key, then `fleet-agent install --token-stdin`.
4. **Confirm.** The console watches fleet-cmdb until the host moves from Pending to Online, then marks the instance **Agent online**. If it has not within the token's lifetime, the instance shows **Enrollment failed** with a one-click re-issue.

Three things make this work:

- **The image pins the agent release and its public key.** fleet-cmdb's guide notes that a template decides which release and key a new VM gets. The weekly image build updates both pins, so new VMs start on a recent release, and signed self-updates handle the rest.
- **The image clears its machine ID.** VMs cloned from one template otherwise share it, which fleet-cmdb's troubleshooting guide calls out. Pre-registering each VM also avoids the "is this a re-enrollment?" question at approval.
- **fleet-cmdb needs a small operator API.** Today only the dashboard issues tokens, and the documented API has agent endpoints only. The addition is one scoped service credential that can pre-register a host and read host state and CIS results, with an audit entry for each use. It needs a spec and an ADR in fleet-cmdb under that repository's own rules.

For VMs that already exist, the Agents page links to fleet-cmdb's dashboard approval flow and does not copy its install commands. fleet-cmdb's guide tells operators to open its steps themselves, because the page that shows the commands could be tampered with.

## Data model and app structure

The console follows the stack of your other two apps: Rails 8.1 on PostgreSQL, Solid Queue, Solid Cache and Solid Cable, Hotwire, deployed with Kamal from GitHub Actions on the self-hosted runner, as a web and a worker container (ADR 0011). Live run logs stream to the browser with Turbo Streams over Solid Cable. Styling uses Tailwind, as Shadetree does, because the console needs more custom components than fleet-cmdb's dashboard.

Core records:

| Record | Holds |
| --- | --- |
| Instance | Name, environment, size, disk, image, network, DNS name, desired state, protected flag |
| InstanceType | A named size (CPU, memory) from the catalog |
| Image, ImageBuild | Version, source ISO checksum, template commit, package manifest, scan score, test result, status |
| Service, ServiceInstall | A catalog entry with its input schema, and one install on one instance with its inputs and last check |
| BackupPolicy, BackupTarget, BackupRun | Schedule and retention, a provider and bucket, each run and each restore test |
| Run, Approval | A job of any kind with its commit, plan summary, log and exit state, and who approved it |
| Integration | A provider connection with encrypted credentials and their age |
| AuditEvent | Append-only record of who or what did what |

Repository layout, mirroring fleet-cmdb's:

- `console/`: the Rails app.
- `tf-config/modules/vm/`: one module replacing the copied VM blocks, with generated `tf-config/projects/<project>/instance_*.tf` beside the hand-written files, which the console never touches.
- `images/`: Packer templates and the hardening role.
- `ansible/roles/`: the service catalog.
- `docs/`: requirements, ADRs and static HTML mockups, approved before views are built.

The console runs on a VM it also manages. That VM is defined by hand in Terraform, imported as an instance, and marked **protected**, so the console can never plan its own destruction.

## Security, secrets and hardening

The console holds the keys to vSphere, Cloudflare, the backups and every VM, so it is the most valuable target in the homelab. The design limits what a compromise of any one part can do.

- **Split web and worker.** The web app has no provider credentials. Only the worker container does, and it receives them in the environment at run time, the way fleet-cmdb's deploy passes settings. Stored credentials are encrypted in the database.
- **Catalog-only execution.** The worker runs a fixed list of job types (plan, apply, image build, service install, backup apply, restore test) with typed parameters. No screen accepts a command line.
- **Apply only reviewed code.** Terraform plans run on the pull request. Apply runs only from a merged commit on `main` after a human approval with a second factor, as fleet-cmdb requires for its sensitive actions. Publishing an image is a separate approval.
- **Least privilege per provider.** A vSphere role limited to one folder and resource pool, a Cloudflare token limited to the zones in use, a GitHub credential limited to op-works (contents and pull requests), and a state-bucket service account for the one prefix.
- **No pull-request code on the LAN worker from forks.** op-works is private today; if it ever becomes public, only reviewed, merged commits reach the worker.
- **Audit and secrets.** The audit log is append-only, and secrets never appear in logs or error messages.
- **Break-glass.** Everything the console does is plain Terraform, Packer and Ansible in git, so you can run it by hand if the console is down.

**Image hardening.** The role is written in your own words, with CIS section numbers as references only, and is described as "CIS-aligned", following fleet-cmdb's ADR 0010. Starting set: key-only SSH with no root login, automatic security updates, a default-deny firewall that opens only the ports a service declares, auditd, a minimal package set, and a verified ISO checksum for every build. The audit side reuses fleet-cmdb's rule engine rather than a second scanner.

## Mockups

Static HTML in [`mockups/console/`](mockups/console/index.html); open `index.html` in a browser. All data on them is sample data, and the size catalog and numbers are placeholders for you to set.

- **Overview:** instance count, newest image, last night's backups, and what is waiting for your approval.
- **Instances:** one table with state, size, image, services, backup status and agent enrollment.
- **Request a VM:** name, size, image, services, backup policy and agent enrollment, with the plan of what will happen and a capacity check.
- **Images:** weekly builds with their gates, scores and vulnerability counts, and an approve button for a candidate.
- **Services:** the Ansible roles as a catalog, with install, dry run and drift.
- **Backups:** policies, recent runs, restore tests and offsite targets.
- **Plan and approval:** the Terraform plan, the generated file and the second-factor approval.

## Roadmap

```mermaid
flowchart LR
  p0[0 Spike<br/>Packer layout<br/>cloud-init boot<br/>agent enrolls] --> p1[1 Foundation<br/>import 6 VMs<br/>read-only<br/>sign-in, audit]
  p1 --> p2[2 Requests<br/>new VM via PR<br/>resize, retire<br/>plan + approve]
  p2 --> p3[3 Images<br/>weekly build<br/>scan, test<br/>approve, promote]
  p3 --> p4[4 Services<br/>role catalog<br/>install, drift<br/>dry-run first]
  p4 --> p5[5 Backups<br/>policies, runs<br/>restore tests<br/>offsite copy]
  api[/fleet-cmdb operator API<br/>built in parallel/] -.-> p1
  api -.-> p2
```

The order puts the riskiest unknown first and the value last. Phase 0 proves the image can boot with cloud-init, grow its disk and enroll an agent; if cloud-init on vSphere fails there, the design changes before anything else is built. Phase 1 imports the six existing VMs read-only, so the console is useful and harmless from the start. Requests come before the image factory because a manual image still works; the factory then removes the manual work. No dates are given, since the phases are gates rather than a calendar. The phases are milestones in [`backlog/config.yml`](backlog/config.yml).

## Risks, alternatives and open questions

**Risks**

- **Cloud-init on vSphere is unproven here.** It reads settings through VMware guestinfo, which has not been tested against your host. Phase 0 exists to settle this first.
- **The console becomes the most valuable target in the lab.** It can create and destroy VMs. The worker alone holds credentials, applies need a second factor, and the console sits behind Cloudflare Access.
- **Generated Terraform versus hand edits.** If you edit a generated file, the console must notice and refuse to overwrite it. The plan is to mark generated files and fail the request on a hand-edited one.
- **Backups and Object Lock conflict.** restic's prune deletes data, which immutable storage forbids. Offsite immutability is a later phase and may need a separate repository with its own prune schedule.
- **A silent weekly build failure.** A broken build that nobody sees leaves the image stale. Every failed or skipped week raises an alert, and the image page shows its age.

**Alternatives considered**

- **Atlantis** instead of a worker for Terraform plan and apply. It is mature and PR-native, but it does not cover images, services or backups, so the console would still need its own worker.
- **Patching the last template** (Packer vsphere-clone) instead of rebuilding from the ISO. Faster, but each image inherits the previous one's leftovers.
- **Console writes state directly** instead of going through git. Simpler, but you lose review, history and rollback.

**Open questions** (tracked as `OQ-*` in [`requirements.md`](requirements.md#12-open-questions))

- Which VM sizes belong in the catalog, and what host CPU, memory and disk should quotas be set against?
- Which offsite provider first: Backblaze B2 or S3?
- What backup retention beyond the current 30 days plus monthly for a year?
- Where does the console VM itself live, and how is it recovered if it is the VM that fails?
- vSphere licensing and API limits were not researched.
- What should the product be called? "Homelab Cloud" is a working name.

Answered while writing this: op-works is a private repository, so pull-request text may name real hosts.

## Sources

As of 2026-11-22.

- [Packer vsphere-iso builder](https://developer.hashicorp.com/packer/integrations/vmware/vsphere/v1.3.0/components/builder/vsphere-iso)
- [Packer vsphere-clone builder](https://developer.hashicorp.com/packer/integrations/vmware/vsphere/v2.0.0/components/builder/vsphere-clone)
- [HashiCorp: enforce CIS benchmarks with Packer](https://developer.hashicorp.com/well-architected-framework/secure-systems/compliance-and-governance/enforce-cis-benchmarks)
- [ovh/debian-cis](https://github.com/ovh/debian-cis)
- [The 3-2-1 backup setup for self-hosters: restic and Backblaze B2](https://dev.to/byte-guard/the-3-2-1-backup-setup-for-self-hosters-restic-backblaze-b2-2mpb)
- [Backblaze: immutable backups and Object Lock](https://www.backblaze.com/blog/what-it-teams-get-wrong-about-immutable-backups-and-object-lock/)
- [restic forum: restic with B2 and Object Lock](https://forum.restic.net/t/anyone-using-restic-with-b2-backblaze-and-object-locks/4277)
- Your repositories: op-works (README, Terraform, Ansible), fleet-cmdb (install-agent runbook, ADRs 0002, 0004, 0006, 0010, 0014, 0023, API docs, backup runbook) and shadetree (ADR 0023).
