# Homelab Cloud console — Requirements

A small cloud console for the homelab: a Ruby on Rails app in this repository that requests and resizes VMs through reviewed Terraform changes, builds a hardened image every week, installs services from a catalog of Ansible roles, manages backups with an offsite copy, and installs and enrolls fleet agents as a service. "Homelab Cloud" is a working name (OQ-7).

This document is the product source of truth: it defines the requirement IDs (`FR-*`, `NFR-*`, `AC-*`) that issues, specs and pull requests cite. The reasoning behind it is in [`proposal.md`](proposal.md). Decisions are recorded as ADRs in [`decisions/`](decisions/README.md) (referenced here as `DEC-nn`). How work is run is in [`../AGENTS.md`](../AGENTS.md); implementation details are in [`backlog/specs/`](backlog/specs/). Every requirement is **proposed** until the owner accepts this document.

## 1. Product summary

The console answers four questions about the homelab:

Scope (owner, 2026-11-22): the console manages **VMs** (Terraform), **services** (Ansible) and **hardened images** (Packer), plus the backups and agent enrollment of those VMs. It does not manage applications.

1. What VMs exist, what are they built from, and does reality match git? — Phase 1
2. Can I get a new VM, or a bigger one, without hand-editing Terraform? — Phase 2
3. Is every new VM built from a recent, hardened, tested image? — Phase 3
4. Are services installed the same way everywhere, and is the data safe offsite? — Phases 4 and 5

Git is the system of record for infrastructure (DEC-01). The console writes generated files to this repository through pull requests, a worker runs Terraform, Packer and Ansible from merged commits, and the console's database holds only what git cannot: runs, approvals, image builds, backup history and the audit log. [fleet-cmdb](https://github.com/hostilecity/fleet-cmdb) stays the system of record for inventory, CIS evaluation and agents.

### Out of scope

- Other users, billing, quotas per user, or multi-tenancy. This is one operator's cloud; a second operator may be added (FR-S.3), not tenants.
- Kubernetes, autoscaling, live migration, or high availability for the console itself.
- Hypervisors other than vSphere. The provider layer is an interface so another could be added later; none is built.
- Replacing fleet-cmdb (Fleet Security in the console and the runbooks since 2026-12-30; the ADRs, specs and code keep the old name). The console never stores inventory or evaluates CIS rules; it reads fleet-cmdb.
- Application deploys, application runtime secrets, and linking app repositories. Shadetree, fleet-cmdb and other apps keep their own GitHub Actions deploys; deploys may be revisited later as a separate decision.
- Application-specific cloud config (for example Shadetree's SES mailer, email routing and Cloudflare email Worker). It lives in the application's own repository and is run there by hand (FR-0.5).
- Free-form commands. No screen accepts a shell command, script, playbook path or Terraform snippet.
- Editing hand-written Terraform (each legacy tenant's `providers.tf`, `backend.tf` and shared lookups). The console owns generated files only (DEC-04); the one exception is deleting an emptied legacy tenant's whole root (DEC-23).

## 2. Design principles

- **Git is the source of truth.** Every infrastructure change is a commit on `main`, reached through a pull request. The console never writes Terraform state or edits vSphere outside an apply of a merged commit, but for one thing: once a volume's Detach is merged, it takes that volume's disk off its instance itself, keeping the file (owner, 2026-12-22, ADR 0001). (DEC-01)
- **Everything is a run.** Every change is a run with a plan or dry run, an approval where it changes something, a live log and an exit state.
- **The web app holds no provider credentials.** Only the worker does. (DEC-03)
- **Catalog only.** The worker runs a fixed list of job types with typed parameters. (DEC-03, DEC-09)
- **Fix it once, in the image.** Disk layout, machine identity, hardening and agent pins are properties of the image, not of each VM. (DEC-05)
- **Break-glass by hand.** Everything the console does is plain Terraform, Packer and Ansible in git, runnable from a laptop if the console is down.
- **Same stack, same workflow.** The console is built like fleet-cmdb and Shadetree: Rails, ADRs, mockups before views. (DEC-02)
- **Names follow today's pattern.** An instance `stg-shadetree` has the DNS name `stg-shadetree-vm.hostilecity.net`; an instance keeps it until the owner renames it (FR-2.3). One requested since 2026-12-23 has no `-vm`: `web-1` is `web-1.example.net` (owner, HOSTNAME-FIELD), so a public app can't have an instance's name in the same domain.

## 3. Architecture

| Component | Technology | Responsibility |
|---|---|---|
| Console web | Rails 8.1, Hotwire, Tailwind | Screens, request forms, approvals, audit log. No provider credentials |
| Console database | PostgreSQL | Instances' observed state, runs, approvals, images, services, backups, audit |
| Worker | Same image as web, own container, Solid Queue | Runs plan, apply, image build, service check and apply, backup apply, restore test. Holds credentials |
| Terraform | `tf-config/` with a shared `vm` module and one root per tenant, each with its own state: `tf-config/tenants/<tenant>/` for tenants the console creates, `tf-config/projects/<name>/` for the four legacy tenants (DEC-10, DEC-23) | VMs and their DNS records |
| Packer | `images/` | Weekly image builds, one per family: Debian 13 from its netinst ISO, Ubuntu 26.04 LTS from its live-server ISO (DEC-20) |
| Ansible | `ansible/roles/` | The service catalog |
| fleet-cmdb | Separate app | Agent enrollment and inventory (through its operator API, DEC-08); CIS results stay there |
| Backups | pg_dump or pgBackRest per instance, to a Google Cloud Storage bucket | Database backups, restores, restore tests, sizes (DEC-18) |

Stack (proposed, DEC-02): Ruby 3.4 and Rails 8.1, PostgreSQL, Solid Queue, Solid Cache and Solid Cable, Hotwire, Tailwind, RSpec.

### Repository layout

```
console/              # the Rails app (Phase 1)
tf-config/
  modules/vm/         # one module replacing the copied VM blocks (Phase 0)
  tenants/
    <tenant>/         # one Terraform root and state per tenant (DEC-10, DEC-23), all generated
      backend.tf providers.tf variables.tf   # written when the tenant is created
      instance_*.tf   # generated, one file per instance; the console owns these
  projects/
    <legacy>/         # the four legacy tenants' roots, emptied by moves, then deleted (DEC-23)
      instance_*.tf   # generated
      *.tf            # hand-written (backend, providers, shared lookups)
    network/ host/    # the system roots: OPNsense (DEC-16) and ESXi port groups (DEC-21); not tenants
images/               # Packer templates and the hardening role (Phase 0, Phase 3)
ansible/roles/        # the service catalog (Phase 4)
docs/
  proposal.md
  requirements.md
  decisions/          # ADRs, one per DEC-nn
  mockups/console/    # static HTML, approved before views are built
  backlog/            # issues.yml, specs/, config.yml, import.rb
```

### Data flow

1. The operator fills a form (request a VM, resize, install a service, attach a backup policy).
2. The console writes the generated file and opens a pull request on this repository; the worker runs `terraform plan` (or an Ansible `--check --diff`) on that commit and the console shows it.
3. The operator approves with a second factor; the console merges the pull request.
4. The worker applies the merged commit on `main`, streams the log, and records the result.
5. The new VM boots from the current image, cloud-init grows its disk, and the services follow: Ansible installs them, the fleet agent among them with a one-time token the worker gets from fleet-cmdb then, and the backup policy.

### Deployment assumptions

- The console runs on its own VM, `console`, in the legacy platform tenant, deployed from the Packer image like any new VM. It is defined by hand in Terraform and marked protected (FR-1.2), so the console can never plan its own destruction. (OQ-4, answered 2026-11-25)
- The dashboard is published through the existing Cloudflare tunnel with Cloudflare Access in front, like fleet-cmdb. The worker is never reachable from the tunnel.
- The worker reaches vSphere, the VMs over SSH, GitHub, Cloudflare, the GCS state bucket and the backup providers. Nothing reaches the worker.
- This repository is private (checked 2026-11-22), so pull requests may name real hosts.
- The console itself is deployed with Kamal, as Shadetree is: GitHub Actions builds the image, and the self-hosted runner runs `kamal deploy` over SSH to the `console` VM, published through the tunnel behind Access (DEC-02, DEC-11).

## 4. Shared foundations — all phases

### FR-S.1 Runs

- Every change is a `Run` of one job type: `plan`, `apply`, `image_build`, `service_check`, `service_apply`, `backup_apply`, `restore_test`, and those later ADRs add (`propose`, `integration_check`, `fleet_preregister` (no longer started since FLEET-AGENT-SERVICE) and `fleet_retire` from ADR 0015, `tenant_assign` from ADR 0021, which assigns a tenant's interface in OPNsense, and `service_install` from ADR 0009's marketplace amendment, a requested VM's first install of its services). Each has typed parameters validated on the server; there is no other job type and no free-form parameter.
- A run records the commit it ran from, who or what started it, its parameters (secrets as names only), a plan or diff summary, the full log (but for a container's logs, which the run never records), start and end times and exit state: queued, running, waiting for approval, succeeded, failed, cancelled.
- Logs stream to the browser while the run is running and are kept afterwards. Secrets never appear in a log; the worker masks every secret value it injects.
- Only one `apply` runs at a time against a Terraform root (Terraform's state lock is the backstop, not the mechanism). A move between tenants holds the target's, the source's and the network project's roots from its merge until it's done, and nothing else applies on them meanwhile, so one move runs at a time (owner, 2026-12-13, DEC-23).

### FR-S.2 Approvals

- A run that changes infrastructure (`apply`, image promotion, `service_apply`, `backup_apply`, retiring an instance) waits for an approval.
- An approval needs a second factor (TOTP, or a recovery code), checked on the server. One accepted code lasts for the working session: 8 hours from the last code, for that signed-in session only. Signing out, 2 hours idle or 12 hours signed in end it, and a page refreshing itself isn't activity. (DEC-06; owner, 2026-12-22)
- A fresh second factor is a new code given for that action. It is always needed to request deleting a volume, replace a database, request removing Cloudflare Access protection, change an integration, or change the authenticator (a new phone, new recovery codes). No approval needs one. (Owner, 2026-12-22)
- Removing an SSH key always needs a new code too. One change needs no other approval than that code: one that only takes that key out of the repository, and whose plan does nothing (ADR 0001's exception). Rejecting it ends what the code allowed. (Owner, 2026-12-28)
- The console asks for a code in one dialog, when an action needs it. Pages and forms have no code box (owner, 2026-12-22), but for setting up a new authenticator and without JavaScript.
- The audit log records which code an action relied on. (Owner, 2026-12-22)
- An apply runs only from a merged commit on `main`, and only if that commit's plan is the one that was approved. If `main` moved, the plan is re-run. An identical plan no longer needs a second approval when main has moved (owner, 2026-12-26); any other is approved again. **Put it back** applies `main` as it is, with no pull request of its own, under the same approval (APPLY-MAIN, ADR 0001's amendment).

### FR-S.3 Operator access

- Sign-in with Google OAuth against an email allowlist; no passwords and no sign-up. Cloudflare Access sits in front. (DEC-06)
- A single operator is expected; the design must not hard-code one.
- Destructive actions require typing the resource's name.

### FR-S.4 Audit log

- Every sign-in, approval, run start and end, integration change, and setting change is recorded with actor, action, target, time and before/after values.
- The audit log is append-only: the application has no update or delete path, and the database refuses updates and deletes.

### FR-S.5 Integrations and secrets

- Settings holds one integration per provider: vSphere, GitHub, Cloudflare, the state bucket, fleet-cmdb, and each backup target. Each shows its status, last successful check and credential age.
- Credentials are encrypted at rest, decrypted only in the worker, and never returned to the browser after saving.
- Each integration has a connection test that proves it works and, where possible, that it has no more access than it needs (for example, that a VM's backup key cannot delete).
- Cloudflare's test also lists the zones' account's Access applications and identity providers, writing nothing, which proves the token's two Access permissions for Cloudflare Access (FR-6.9, ADR 0025); it records the account, the applications' hostnames and whether there is a One-time PIN login method. These reads are optional results, as Cloudflare Tunnel's: their failure refuses only Cloudflare Access, never the integration's other uses.
- fleet-cmdb's is a service credential for its operator API (its ADR 0033), on its private agent hostname. The test proves it holds `hosts:read`, `hosts:preregister`, `hosts:retire` and `hosts:reenroll` (owner, 2026-12-21: a rebuilt instance's fleet agent keeps its host), without writing anything, and names a scope that is missing. (ADR 0015 as amended)

### FR-S.7 Tenants

Renamed from Projects (owner, 2026-12-13, DEC-23): "project" becomes "tenant" in the console's screens, code and docs.

- A tenant groups VMs for one purpose. Each tenant is one Terraform root with its own state (a prefix in the state bucket), an Ansible inventory group, and an optional capacity quota inside the host total. (DEC-10)
- **Legacy tenants** are the four former projects: **homealert** (`security`), **fleet** (`fleet`, `sandbox`), **shadetree** (`shadetree`, `stg-shadetree`) and **platform** (`lb`, which runs cloudflared and the GitHub runner, and the console's own VM). Their roots stay at `tf-config/projects/<name>/` with state prefix `projects/<name>`. They never get a VLAN and never take a new VM; their VMs leave one at a time by moving into another tenant, and an emptied legacy tenant can be deleted, which removes its root (DEC-23).
- **New tenants** are created from the console with a name and a posture (FR-6.7). Each gets a generated root at `tf-config/tenants/<name>/` with state prefix `tenants/<name>`. Tenants are database rows, so creating one needs no restart.
- **Names.** A new tenant may share a legacy tenant's name: internally a legacy tenant's key is `legacy/<name>` and a new one's the plain name. Both show the name, and a legacy one carries a Legacy tag. Their pages are `/tenants/<name>` and `/tenants/legacy/<name>`. VM names are unique across all tenants.
- Instances, service inputs and their secrets, backup policies, alerts and the overview are scoped to a tenant, and every list filters by it in its own filters (a Tenant select whose value is a query parameter, never carried to other pages), and each tenant has its own page (PROJECT-PAGES, owner, 2026-12-12). Images, the service catalog, integrations, sign-in and the audit log are shared; audit entries record the tenant.
- The DNS zone is chosen per VM, independent of its tenant: each instance file names its zone, and the A record is `<name>.<zone>`, or `<name>-vm.<zone>` for an instance made before HOSTNAME-FIELD, unless it was renamed to another. A move between tenants doesn't change it. The Cloudflare token covers every zone in use (NFR-1, DEC-23).
- Plans and applies run per tenant root, so a plan for one tenant cannot change another's resources; a move between two tenants is one reviewed change that plans each root with its own credentials.

### FR-S.6 Look and feel

- The console looks like a light cloud console: a top bar with a search box (FIND-ANYTHING, owner, 2026-12-26, who had it removed on 2026-12-12), the bell, which lists what needs you live, and the account menu (no Help button: TOPBAR-BELL; no tenant picker, since each tenant has its own page and each list its own Tenant filter: PROJECT-PAGES; owner, 2026-12-12), a left navigation (Overview, Tenants, Instances, Disks, Images, Activity, Settings; Projects became Tenants, DEC-23; no Backups or Services area, since backups are part of each VM's PostgreSQL tab and services are managed on each instance's page: owner, 2026-12-17), tables with status icons, and blue text actions in each page header. The approved screens are in [`mockups/console/`](mockups/console/index.html).
- Times are in each person's own time zone, taken from the browser the first time and changed on Your account; the exact UTC time stays one hover away. A schedule keeps its local time when the clocks change. Logs and files stay in UTC. (LOCAL-TIME, owner, 2026-12-26)
- Every page works at phone width: the navigation stacks and wide tables scroll inside their box.
- **The change is the story, runs are its steps** (owner, 2026-12-21): one change page is followed from start to finish, and its runs are steps inside it. (CHANGE-PAGE, CHANGE-STEPS, ACTIVITY-CHANGES)
- **A change's page lists its steps live** (owner, 2026-12-21): each with its state, its time and its own log lines, opened in place. The change shows as done only once the runs that follow its apply are done too, on the page only: its own state, holds and retries don't wait for them. A step whose worker stopped shows as failed, never in progress. (CHANGE-STEPS)
- **A change's Technical details start closed** (owner, 2026-12-21), and open by themselves when the plan deletes or replaces anything, a single rule or DNS record included. (CHANGE-PAGE)
- Agent status is a column on Instances, not its own area (owner, 2026-11-25). The mockups were approved as drawn on 2026-11-25.

## 5. Phase 0 — Spike: prove the image and the module

Phase 0 builds nothing in Rails. It settles the riskiest unknowns by hand, in this repository, so the console automates something that already works.

### FR-0.1 Image layout

- A Packer `vsphere-iso` build in `images/` builds a Debian 13 image from the ISO, with its checksum verified, and exports it as one OVA with a SHA-256 checksum. The homelab is a standalone ESXi host with no vCenter, so there are no vSphere templates or clones: VMs are deployed from the OVA. (DEC-05)
- The disk has one root partition, last on the disk, and no swap partition; a swap file is created on first boot.
- The machine identity is cleared (`/etc/machine-id` empty, SSH host keys removed) so each VM deployed from the image generates its own.

### FR-0.2 First boot with cloud-init

- cloud-init reads its configuration from VMware guestinfo set by Terraform: hostname, SSH keys, and user data.
- On first boot it grows the root partition and filesystem to the disk size.
- It no longer installs the fleet agent: the worker's Ansible run installs it as a service, after first boot or later (FR-4.1, FLEET-AGENT-SERVICE, ADR 0008 as amended).

### FR-0.3 VM module

- `tf-config/modules/vm/` creates one VM and its Cloudflare A record from a name, size, disk, image and network. The record is the VM's name, or `<name>-vm` for one made before HOSTNAME-FIELD (2026-12-23). (DEC-04)
- One existing VM (`sandbox`) is moved into the module with `moved` blocks and a plan that shows no changes.

### FR-0.4 One state per project

- The single `tf-config/` root is split into one root per project (FR-S.7) by moving state, not by recreating anything: each VM and its DNS record leave the old state and enter their project's state, with backups of both states taken first. (DEC-10)
- `instance_sandbox.tf` moves into `tf-config/projects/fleet/`.
- These project roots are now the legacy tenants' (FR-S.7, DEC-23); their paths and state prefixes are kept.

### FR-0.5 Application config leaves this repository

- Shadetree's SES configuration, email routing, the support-email Worker (`cloudflare-workers/shadetree-support-email`) and their getshadetree.com DNS records move to the Shadetree repository as their own Terraform root and state, documented there and run there by hand.
- The move is by state, so nothing is recreated; the SES SMTP access key is either moved with its state or rotated during the move.
- Afterwards no resource for an application's own cloud services remains in this repository.

### Phase 0 acceptance criteria

- [ ] **AC-0.1** A VM deployed from the Packer image's OVA with a 60 GB disk boots with a root filesystem of about 60 GB and no manual step
- [ ] **AC-0.2** Two VMs deployed from the same image report different machine IDs to fleet-cmdb and both reach Online without dashboard approval
- [ ] **AC-0.3** Moving `sandbox` into the `vm` module produces a Terraform plan with no changes
- [ ] **AC-0.4** After the split, every project root plans with no changes, and the old root holds no VM or VM DNS record
- [ ] **AC-0.5** The Shadetree repository's new root plans with no changes, and this repository plans with no SES, email-routing or Worker resources

## 6. Phase 1 — Foundation: a read-only console

### FR-1.1 Console app and deployment

- A Rails app in `console/` with sign-in (FR-S.3), the audit log (FR-S.4) and integrations (FR-S.5), deployed by Kamal from GitHub Actions as a `web` role and a `worker` role from one image. (DEC-02, DEC-03, DEC-11)
- `console/config/deploy.yml` is the deploy configuration. Only `web` sits behind kamal-proxy; `worker` has no proxy and no published port. Provider credentials and the decryption key are in the `worker` role's environment only, so a spec over the rendered configuration can show the web container has none (AC-1.3).
- A deploy never interrupts a run that is applying changes: it refuses to start while one is running, pauses new runs while it runs, and the old worker finishes its current run on shutdown (DEC-11).
- The app and its PostgreSQL share the Docker network `kamal` on the `console` VM, created with a fixed subnet by the Ansible postgres tasks, as for Shadetree (DEC-11).

### FR-1.2 Instances, imported

- The console lists every VM in the Terraform root, read from git and from Terraform state, with its observed state from vSphere: power state, CPU, memory, disk, IP address, DNS name, image.
- Each instance shows drift: a difference between git, state and vSphere is flagged with what differs. An instance or a tenant that differs from `main` has **Put it back**: a change with no pull request, whose plan is of `main` as it is, for the whole tenant, and lists every difference. A merged change that wasn't applied is finished on its own page, and network rules aren't covered yet. (Owner, 2026-12-26; APPLY-MAIN) For safety it never deletes, replaces or creates an instance or a disk, and doesn't change an instance that is suspended, which would wake it. One that is off is turned on for it, then off again, as by any change. (APPLY-MAIN's design)
- Each instance can be marked **protected**; the console never offers to retire or shrink a protected instance, and refuses any plan that destroys one.
- The six VMs that exist today are moved into the `vm` module and generated files in their legacy tenant's root (FR-0.4), each with a plan that shows no changes.

### FR-1.3 Agents

- Each instance shows whether it has the fleet agent (its services file lists it) and links to the host in fleet-cmdb. (DEC-08, FLEET-AGENT-SERVICE)
- An instance whose host the console pre-registered shows its liveness ("Online in fleet-cmdb"), read through fleet-cmdb's operator API after each install and services check. No compliance scores are shown (owner, 2026-12-06). The console uses the API to pre-register and retire hosts too (FR-2.3, FR-4.1, ADR 0015).
- An instance without the agent gets it from its Services tab, like any service (FR-4.1); the console shows no install commands.

### FR-1.4 Overview and activity

- The overview says first what needs the owner: the console's worker when it hasn't been heard from for 3 minutes (QA-WORKER-DOWN), failures, then approvals, then what can wait, those of the same kind in one row. It counts what the bell counts, and says that everything is running well only when everything was checked lately. A database without a backup is among them. (OVERVIEW-V2, owner, 2026-12-23)
- The most urgent of them is in one strip under the title, tinted by how bad it is, with its link; the rest open under it. (OVERVIEW-STRIP, owner, 2026-12-31)
- A new console's overview is its setup steps, in the order to do them, until the first instance runs. (FIRST-RUN, owner, 2026-12-26)
- Below it are the tenants in the network of their posture with who reaches whom, from the inbound rules on main; what is reserved of the host; and the newest changes. The internet, tunnels and outbound rules to aliases aren't drawn, and backups have no panel. (OVERVIEW-V2, owner, 2026-12-23)
- Activity lists every change first, with one status each, filterable by tenant, type, instance and status. Every run stays reachable under Checks and backups, with the same filters and its log: runs that belong to no change by default, or every run. Both are grouped by day, and what needs the owner, is under way or didn't finish is one press away, with how many there are. (Owner, 2026-12-21 and 2026-12-24; ACTIVITY-CHANGES, NEW-LOOK)
- Except the system's scheduled reads for a VM's service tabs (the GitHub runner's every 5 minutes, PostgreSQL's hourly): while queued, running or once succeeded they're left out of Activity and a tenant's Activity tab; a failed or cancelled one is listed, a read someone started (Refresh) is listed like any run, and every read keeps its run page, linked from its VM's tab. (Owner, 2026-12-17)
- The bell lists what waits on the owner on every page: the console's worker when it isn't running, first (QA-WORKER-DOWN), approvals, every change that needs attention, each once (owner, 2026-12-22), failed runs that belong to none of those and weren't run again, backup problems, databases without a backup and what else is wrong with an instance, those with the same in one item (OVERVIEW-V2). It's read from the console's own records on each page load, with nothing stored or marked read, and an item goes once it's dealt with. An empty bell means nothing needs the owner. (TOPBAR-BELL, owner, 2026-12-12)

### FR-1.5 Fleet agent version

- *(Owner, 2026-12-17: these replace Settings, Fleet agent and the version file `tf-config/generated/fleet_agent.tfvars` of #104 and ADR 0013, which are gone.)*
- The release is chosen when the fleet agent is installed: the install dialog, and the agent's card in Request instance's Services step, offer the releases fleet-cmdb serves (its `agent-v` tags on GitHub that its agent API serves, and that the instance's image family supports), the latest preselected. The choice is the service's version input in the instance's services file. (ADR 0008 and 0015 as amended)
- While fleet-cmdb's releases can't be read, the install is refused and says why.
- Upgrades and rollbacks of running agents are fleet-cmdb's: a rerun never changes an enrolled agent's version, and the console has no downgrade guard.
- Image builds verify, and record, the latest release fleet-cmdb serves when the build starts; when it can't be read, the build skips that check and says so.

### Phase 1 acceptance criteria

- [ ] **AC-1.1** All six existing VMs appear with their real size, IP address and DNS name, and the Terraform plan after the import shows no changes
- [ ] **AC-1.2** Changing a VM's memory in vSphere by hand shows that instance as drifted within one refresh
- [ ] **AC-1.3** The web container's environment contains no provider credential (checked by a spec over its configuration)
- [ ] **AC-1.4** Each existing VM shows its fleet-cmdb state, and a sign-in by an address not on the allowlist is refused

## 7. Phase 2 — Requests: new, resized and retired VMs through pull requests

### FR-2.1 Size catalog and capacity

- Instances pick a size from a catalog (`InstanceType`: name, vCPU, memory, default disk) or a custom size. The catalog is a setting. (OQ-1)
- The operator enters the host's total vCPU, memory and disk once. A request that would exceed it is refused, and one that would pass 80% shows a warning. Every current instance counts, and every current volume, attached or not, at the larger of its declared and recorded size; a grow counts what it adds. (QA-VOLUME-CAPACITY)

### FR-2.2 Request a VM

- The form takes hostname (name and domain), size, disk, image, services and backup policy. The fleet agent is one of the services, **opt-in**, not offered where the image family has no agent release (FLEET-AGENT-SERVICE). It starts on a ready tenant's page and the VM goes into that tenant, on its VLAN; there is no network to choose (FR-6.7). Legacy tenants take no new VM. The DNS zone is one of those the Cloudflare token reached at its last passing check; with more than one, none is preselected and a request without one is refused (DEC-23).
- The form has four steps: Instance, Volumes, Services and Review. Volumes and Services can be skipped. Going back keeps what was typed, and nothing is requested until Review is submitted. (Owner, 2026-12-22; REQUEST-STEPS)
- When the request has a volume, each service that stores data, one added because another needs it included, asks which disk it goes on, with none preselected. Review shows where each service's data will live. (Owner, 2026-12-22; REQUEST-STEPS)
- When the agent is picked, the worker **pre-registers the host in fleet-cmdb** through its operator API when it installs the VM's services after the apply, and gets its one-time token; nothing is pasted. Picking it needs the fleet-cmdb integration set up. A host fleet-cmdb already has under that name is reused only if the console pre-registered it and it has never enrolled; otherwise the install fails and says why. (DEC-08, ADR 0015 as amended)
- The name must be a valid hostname, unique across all tenants (a duplicate is refused with the tenant the existing VM is in), and without a DNS record in its zone already. The worker asks Cloudflare's API when it proposes the request; the console never looks a new name up in DNS. A VM's name is its vSphere name, hostname, fleet-cmdb host and access file name (DEC-23). A rename changes all but the fleet-cmdb host's, which the owner changes there (FR-2.3). A new VM can't take a name that another instance's backups are kept under.
- Submitting writes `tf-config/tenants/<tenant>/instance_<name>.tf` (and its services file, FR-4.2), opens a pull request, runs the plan on it, and shows a plain summary made from that plan, with the plan and the changed files in Technical details (owner, 2026-12-21; CHANGE-PAGE).
- The new instance lets in the keys main lists, the console's own and a deploy key of its own. That key is made on Review: the browser makes the pair, the private half is downloaded once and never sent, and the public half goes in the request's change. A public key can be pasted instead, also one another instance has, and it can be said not to be needed. The approval says whose keys the instance gets, and who made its deploy key. (Owner, 2026-12-28; DEPLOY-KEY-INSTANCE)
- An instance's deploy key stays with it through a rebuild, a rename and a move to another tenant, and goes when it is retired. An instance without one gets it in its Settings, with an approval. One that has one gets another there in one change: the new key goes on and the old one comes off in the same write, once the instance can be reached, and until then the old one stays. It is removed there with a new code each time, and no approval page: out of git first, then off the instance (FR-S.2). An instance takes its old keys back by itself unless the console signs in to it anew. One that is off or can't be reached is named, and gets the key later. No plan makes or rebuilds an instance whose key's file isn't the key that was approved, or isn't one plain public key. (Owner, 2026-12-28; DEPLOY-KEY-INSTANCE)
- Settings, SSH keys lists who can sign in to the instances: the keys on every instance, each instance's deploy key, where one is missing, and the keys that were added by hand. It is read on each instance once a day, and when asked. One whose last read failed, or was long ago, is named with why and when it was last read, and never counts as having a key. (Owner, 2026-12-28; SSH-KEYS)
- Settings, SSH keys adds a key to every instance: a public key and a name, in a change that waits for an approval. Once it is applied, the key goes on the instances that are there, and one that is off gets it later. A key that main lists and nobody added in this console is named, and until it is kept with a code no instance is made and no key goes on one. (Owner, 2026-12-28; SSH-KEYS)
- Settings, SSH keys removes such a key with a new code each time, and no approval page (FR-S.2). From then on no instance is made with it, and it comes off every instance that can be reached, the others once they are back. The last of the owner's keys can't be removed, nor the console's. (Owner, 2026-12-28; SSH-KEYS)
- Settings, SSH keys rotates one of the owner's keys: he pastes the new public key, in a change that waits for an approval. Once it is applied, the new key takes the old one's place on every instance in one write. One that is off or can't be reached is named, and swaps when it is back. If the new key is wrong, he rotates it again or adds another. (Owner, 2026-12-29: "Swap at once"; SSH-KEYS)
- Settings, SSH keys rotates the console's own key with one approval. The worker makes the new key and puts it on every instance. It becomes the console's once the console has signed in with it alone on all of them, and the old one goes once a backup of the console's database from after that has passed its check. No instance is ever without a key the console has. Rotate is refused until such a backup has succeeded once. An instance that is off is waited for, or the rotation is finished without it, with a new code. (Owner, 2026-12-28; SSH-KEYS)
- On approval the console merges the pull request and the worker applies it (FR-S.2).
- The token is never shown or stored: the worker gets it when it installs the agent and passes it to that Ansible run's environment only, from where the role hands it to the agent's installer on stdin. It never appears in git, a services file, the plan output, logs, Activity, a command line or the browser. A pre-registration that fails (fleet-cmdb down or refusing) fails that install, says why, and can be tried again.

### FR-2.3 Rename, resize and retire

- Rename changes an instance's name, its DNS name or both, through the same pull-request path and one approval: in the console, vSphere, DNS, access rules, tunnels and the server's own hostname. The DNS name follows the new name, with `-vm` only if it has that now, but can be edited; the old one stops working at once. The instance isn't restarted and keeps its address, volumes and backups. A plan that would delete or replace an instance, a volume or a disk is refused, whether the instance is protected or not. Each step that stops says what is true, and Try again finishes it. (owner, 2026-12-22; INSTANCE-RENAME)
- Resize changes vCPU, memory or disk through the same pull-request path. A smaller disk is refused. A change that needs the VM off is shown in the plan and needs a confirmation.
- Every VM, whether the console created it, it was imported or it moved between tenants, is written in one VM module shape, so Resize changes CPU, memory and disk the same way for each (owner, 2026-12-13, DEC-23).
- The system disk grows from the instance's Disks tab (FR-7.1), not Resize, with the same rules: it grows, never shrinks (owner, 2026-12-19, ADR 0017 amendment). The console then grows the partition and the filesystem in the guest itself, whatever made the instance, without a restart, or says why it can't before the Grow is asked for (owner, 2026-12-23, SYSTEM-DISK-GROW).
- Retire removes the generated file, and its services file if it has one, through the same path, requires typing the instance's name, and is refused for a protected instance. Backups of a retired instance are kept until their policy expires them.
- Once a retire is applied, the console retires the VM's host in fleet-cmdb, passing its hostname, if the console pre-registered it: that host, by the id fleet-cmdb gave it, and no other. A host enrolled by hand is left to the operator, with a link to it in fleet-cmdb. fleet-cmdb being down or refusing never blocks or undoes the retire: the change shows where the host stands and can try again. (ADR 0015)

### FR-2.4 Generated files

- Generated files carry a header saying so and a checksum of their content. If a generated file was edited by hand, the console refuses to overwrite it and shows the difference.
- The console never edits a file it did not generate. Besides instance files, it generates a new tenant's `backend.tf`, `providers.tf` and `variables.tf`, and a move's `import_<name>.tf` and `removed_<name>.tf`. It deletes an emptied legacy tenant's whole root, hand-written files included, only when that root's state is empty and through a pull request the owner approves, and nothing else it didn't write (DEC-23).

### FR-2.5 Reboot, stop and start

- An operator can reboot an instance from its page: a clean restart of its guest, confirmed in a dialog, with a second factor (FR-S.2), no pull request and no approval. It is refused while a change or a backup runs on it, and for the console's own instance. The page shows when it is back. (Owner, 2026-12-22)
- A reboot and an apply on the same tenant's root never overlap: the earlier one goes first.
- An operator can stop an instance and start it again, each with a second factor and no approval, and refused as a reboot is. A stop shuts the guest down cleanly and never cuts its power: one that doesn't shut down in time stays on, and the page says so. A protected instance can be stopped. (Owner, 2026-12-26)
- An instance stopped from the console isn't among what needs the owner, nor are checks that fail only because it is off, nor what its services and backup checks found before, until it is started by any means. One that goes off in any other way is. (Owner, 2026-12-26)
- A change that finds an instance off leaves it off, a rebuild once its services are installed. The stop after it waits for a backup, and one that fails is among what needs the owner. (Owner, 2026-12-26)

### Phase 2 acceptance criteria

- [ ] **AC-2.1** Requesting a VM from the form produces one pull request with one new file, a plan of one VM and one DNS record, and after approval a running VM that resolves as `<name>.<domain>` (`<name>-vm` before HOSTNAME-FIELD)
- [ ] **AC-2.2** Growing a disk from 40 to 60 GB through the form ends with a root filesystem of about 60 GB inside the guest, with no shell session
- [ ] **AC-2.3** A request that exceeds host capacity, a disk shrink, and a retire of a protected instance are each refused with the reason
- [ ] **AC-2.4** An apply cannot run from an unmerged branch, and an approval without a valid second factor is refused

## 8. Phase 3 — Images: the weekly factory

### FR-3.1 Weekly build

- A scheduled run builds a new image every week (default Sunday 03:00), and on demand. (DEC-05)
- Each build records version (`<family>-YYYY-wNN`, such as `debian13-2026-w49`), ISO checksum, `images/` commit, package list, agent release pinned, and the log.
- Images come in families, one per OS release (FR-8.1): each enabled family is built weekly, one build at a time.

### FR-3.2 Gates

- Each build is hardened by the CIS-aligned role (FR-3.4), then tested on a throwaway VM: it boots, cloud-init runs, the disk grows, and the fleet agent's release downloads and passes its signature check.
- Hardening and vulnerability results are fleet-cmdb's, for the VMs it tracks; the console shows no compliance scores or counts and gates on none (owner, 2026-12-06).
- The throwaway VM never enrolls, and is removed after the test, whatever the result.
- A failure at any gate leaves the current default image in place, marks the build failed with the gate that failed, and raises an alert.

### FR-3.3 Promotion and retirement

- A build that passes every gate is a candidate. Promoting it to its family's default is an approval (FR-S.2).
- New requests use their family's default image. Older builds are retired once no instance uses them and they are older than a set age; their OVA files are deleted.
- Each instance shows which image it was built from and how old that image is.

### FR-3.4 Hardening role

- The role is written in the owner's own words, with CIS section numbers as references only, and is described as "CIS-aligned", never "compliant" (fleet-cmdb's ADR 0010 rule).
- Starting set: key-only SSH with no root login, unattended security updates, a default-deny firewall that opens only ports a service declares, auditd, a minimal package set.

### Phase 3 acceptance criteria

- [ ] **AC-3.1** A scheduled build runs without a person, and its page shows every gate's result and the recorded facts
- [ ] **AC-3.2** A build that fails a gate never becomes default, and the alert names the gate
- [ ] **AC-3.3** After promoting a build, the next requested VM is built from it, and a VM's page names its image

## 9. Phase 4 — Services: the role catalog

### FR-4.1 Catalog

- A service is an Ansible role in `ansible/roles/` with a catalog entry: name, version, description, typed inputs (with defaults and which are secrets), dependencies, the ports it opens, a check, and what uninstall does. (DEC-09)
- The first entries come from today's task files: Docker, Postgres container. The fleet agent and the backup agent are services too.
- The GitHub Actions runner registers to one target per install, an organization or one repository, picked from the GitHub App's installations, with a count of runners for parallel jobs; target and count can be changed at any time, and Remove deregisters every runner (owner, 2026-12-19; RUNNER-REGISTRATION-SCOPE).
- The fleet agent is added and removed at any time from a VM's Services tab (FLEET-AGENT-SERVICE): installing it gets a one-time token from fleet-cmdb and Ansible installs the pinned release, its signature checked against fleet-cmdb's release key at that release's tag, and enrolls it; a rerun changes nothing. Removing it, after the VM's name is typed, really uninstalls it and retires its host in fleet-cmdb. It isn't offered on an image family no agent release supports.
- Plausible, web analytics for the owner's sites, runs on an instance with its own databases, and is opened at the hostname given at install, or with none only on the owner's network at the instance's own address (owner, 2026-12-22 and 2026-12-30; PLAUSIBLE-SERVICE).

### FR-4.2 Install and drift

- An instance's desired services and their non-secret inputs live in git beside its Terraform file (`tf-config/tenants/<tenant>/instance_<name>.services.yml`, or a legacy tenant's `tf-config/projects/<name>/`), so the pull request shows them. Secrets are referenced by name and injected by the worker.
- Installing a service writes that file through a pull request; after merge the worker runs the role with `--limit <host> --tags <service>`.
- A **Check** run uses `--check --diff` and changes nothing. The services page shows each install as in sync, drifted or failed, with the diff.
- One apply happens outside a change: PostgreSQL's minor upgrade, from its tab with a second factor (FR-S.2), applies the postgres and backup_agent roles with variables that pull `postgres:17` again; the services file doesn't change, only the image, and it runs only while the last check is in step (SERVICE-TABS-POSTGRES, ADR 0003's amendment, for the owner's approval).
- An instance with Docker has a Docker tab: its containers with their state and details, read hourly and by Refresh; a restart of all of them or one, confirmed, which waits its turn with whatever else works on the instance; and removing unused images, confirmed. No restart starts a container that is down while another of the same app and role, or of the same Compose service and number, is up, or a newer one is paused or left down by a restart. The console's own instance can't be restarted from it. (Mockups approved by the owner, 2026-12-23; SERVICE-TABS-DOCKER)
- A container's last log lines are read only when an operator asks, and shown only to them. Known passwords and keys are hidden; others can still show. The lines are never stored in a readable form. Who asked, for which container and how many lines are audited.
- On the console's own instance, nothing the console does may take down the database, Docker or the instance its worker is using. So the web app and the worker both refuse there: backups with pgBackRest, or from it to pg_dump, PostgreSQL off Kamal's network, Restore with Replace, the minor upgrade, a restart of its containers, removing its unused images, a resize and a retire. Nor does the worker ever apply the docker and postgres roles there, so a change of either role on main can't restart them: its check says what differs, and they are added, changed and removed by hand. Daily pg_dump is applied as anywhere.

### FR-4.3 Inventory and inputs

- The worker generates the Ansible inventory from instances; the hand-kept `ansible/hosts` and per-environment `group_vars` are replaced by instance inputs (for example the Shadetree staging database names), with a check that produces no changes on the existing hosts.

### Phase 4 acceptance criteria

- [ ] **AC-4.1** Installing PostgreSQL on a new VM from the form produces the same databases and user as the current `shadetree_staging` setup
- [ ] **AC-4.2** A Check run on a host whose container was changed by hand shows it drifted, and changes nothing
- [ ] **AC-4.3** A service input marked secret never appears in git, the run log or the browser after saving. A password that the console makes is shown once, in the answer to the request that saves it, and never again (owner, 2026-12-28, with #661)

## 10. Phase 5 — Backups and offsite copies

### FR-5.1 Policies

- Each instance with the postgres service has one database backup policy (owner, 2026-12-06), set on its PostgreSQL tab (DEC-18; SERVICE-TABS-POSTGRES, for the owner's approval):
  - **pg_dump**: a full logical dump (`pg_dump -Fc`) every day, week or month at a set time, for small databases, kept as long as the bucket's lifecycle rule for that period says (set by the owner; the console holds no key that can change the bucket). Restores into any Postgres version.
  - **pgBackRest**: a full physical backup weekly (Sundays at a set time), differentials on the other days, and WAL archived continuously, kept for a number of full backups. For large databases, or where losing more than a minute or so of data isn't acceptable; restores to any point in the kept window, on the same major version.
  - **None.**
- A schedule runs at its time in its zone all year, and once, an hour later, on the night when the clocks skip its hour (LOCAL-TIME, owner, 2026-12-26). One from before schedules had a zone keeps running at the same moment, in UTC, until a zone is chosen for it.
- Only an app's own databases are backed up; Solid Queue, Cache and Cable databases (`*_queue`, `*_cache`, `*_cable`) are left out unless chosen.
- Volumes aren't backed up as files (ADR 0017): what matters on them is the database, taken by its policy.
- Applying a policy applies the backup-agent service with Ansible (FR-4.2); it is not a Terraform change. pgBackRest switches the postgres service to an image with pgBackRest in it.
- **Back up now** takes one backup outside the schedule by the method's own unit (a pg_dump of each database, or a pgBackRest differential), refused while one runs, and the tab reports it from the backup check that follows (SERVICE-TABS-POSTGRES).

### FR-5.2 Agents and keys

- pg_dump runs from a systemd timer on the VM, inside the instance's postgres container (so at the server's own version), and encrypts each dump on the VM with `age` to the console's public key before it leaves.
- pgBackRest runs inside the postgres container: `archive_command` pushes WAL, and a systemd timer runs the full and differential backups. Its repository is encrypted (`repo1-cipher-type`), with a passphrase per instance derived from the console's `age` identity (HMAC-SHA256 of `pgbackrest:<instance>`).
- The VM's bucket key can only add objects under `pgdump/` for pg_dump; pgBackRest's key can add, read and delete under `pgbackrest/`, as pgBackRest expires its own backups. One pgBackRest key serves every pgBackRest instance (a key per instance would be a bucket change per instance); the bucket's soft delete covers its misuse. The worker gets each VM only the key its method needs. Restores use the worker's key.
- The `age` private key is sealed in the console and also kept offline by the owner; each pgBackRest passphrase is derived from it, so that one copy is enough. Without it, nothing can be restored if the console is lost.

### FR-5.3 Target

- One Google Cloud Storage bucket the owner creates by hand (OQ-2), configured as the "Backup bucket" integration: the bucket name, and one sealed bundle of a create-only key for pg_dump, a key for pgBackRest, a read key for the worker's restores and restore tests, and the `age` identity. The integration's check proves the create-only key can't read or delete, the read key can't delete, and pgBackRest's key can't reach `pgdump/`.
- Layout: `pgdump/<period>/<instance>/<database>/<time>.dump.age`, where period is `daily`, `weekly` or `monthly`, and `pgbackrest/<instance>/`. Bucket lifecycle rules delete pg_dump objects by period, matched by prefix (for example `pgdump/daily/` after 30 days, `pgdump/monthly/` after 365); pgBackRest expires its own.
- The bucket has soft delete for at least 30 days, the Standard storage class (colder classes charge for early deletion), uniform bucket-level access and public access prevention.

### FR-5.4 Runs, restores and restore tests

- Each backup reports to the console: time, size, result; for pgBackRest also the last archived WAL and the window it can restore to.
- A restore test restores the latest backup into a scratch Postgres and checks row counts of chosen tables, on the policy's schedule (by default weekly).
- A restore goes into a new database beside the original by default. Replacing the original asks for the database's name and a fresh second factor, is refused while a backup runs, takes the app off the database (its connection limit set to 0 and its sessions ended, its grants and containers left alone) and backs up the current database first, then keeps the original under another name. The copy keeps its objects' grants and gets the original's owner, database grants and settings; its objects belong to the app's user (SERVICE-TABS-POSTGRES, for the owner's approval). pgBackRest restores to a chosen point in time.
- An overdue or failed backup, WAL archiving that falls behind, or a failed restore test raises an alert and shows on the overview and the instance's page.

### FR-5.5 Database and volume sizes

- The worker samples every day each database's size (`pg_database_size`) and each volume's filesystem usage, and keeps the samples. The instance's PostgreSQL tab charts a database's size over time with its volume's size as a limit, shows the growth over 90 days, and estimates when the volume will be full. Samples download as CSV.
- A volume expected to be full within 30 days at its 90-day rate raises an alert.

### Phase 5 acceptance criteria

- [ ] **AC-5.1** shadetree on pgBackRest restores into a new database to a point in time ten minutes ago, and a VM on pg_dump has its dump in the bucket after its scheduled time, with a passing restore test.
- [ ] **AC-5.2** A VM's pg_dump key is refused by Google Cloud Storage when it tries to read or delete a dump.
- [ ] **AC-5.3** Stopping a VM's backup timer, or pgBackRest's WAL archiving, raises an alert within one day.
- [ ] **AC-5.4** The PostgreSQL tab shows a database's daily size for the last 90 days and when its volume will be full.

## 10a. Network access policies

The owner asked for these on 2026-12-06, outside the console's phases. See [ADR 0016](decisions/0016-access-policies-in-opnsense.md).

### FR-6.1 OPNsense through Terraform

- A `network` Terraform project, with its own state, manages OPNsense firewall rules and aliases through an OPNsense provider. The OPNsense API key is an integration sealed to the worker.
- The console manages only the rules and aliases it creates (in OPNsense's automation filter, aliases named `opw_…` and rules described `opw …`; [ADR 0016](decisions/0016-access-policies-in-opnsense.md)'s as-built note), never hand-made ones.

### FR-6.2 Exposures

- An instance can expose a named port or group of ports, each with a protocol: for example `postgres 5432/tcp`, or `web 80,443/tcp`. Exposing alone allows nothing.
- Since ACCESS-PORTS (owner, 2026-12-16; approved and merged in pull requests #299 and #302): a VM in a tenant only exposes ports, saved at once in the console's database with no approval and no firewall change, audited ([ADR 0001](decisions/0001-git-is-the-source-of-truth.md)'s exception for exposures). A port a rule targets can't be removed. A VM on a legacy /24 is read-only, its `access_<name>.tf` as it is.

### FR-6.3 Access grants

- Access to an exposure is requested for one of three sources: another instance, a whole network (public, protected or private), or the internet. An internet source is a port forward from OPNsense's WAN address to the exposure.
- With tenants (FR-6.7, ADR 0021), the sources are a tenant, a legacy network or the internet. An instance source stays only for VMs still on a legacy network (proposed). A VM in a tenant takes them as its tenant's posture allows ([ADR 0024](decisions/0024-tenant-postures-explicit-egress.md), owner, 2026-12-15): public all of them; protected no internet; private only protected tenants, never a public or private tenant, a legacy network, a VM on one or the internet. Only public takes the internet (a port forward). A grant from its own tenant is refused as already allowed, and a grant the posture refuses is refused by the console, the generated access file and the network project's plan, never silently dropped.
- A grant is a change request: a plan of the rules it adds, approval with a second factor (FR-S.2), and an apply from main. Revoking a grant is a change request too.
- An instance's page lists what it exposes and who may reach it; retiring an instance removes its exposures and grants in the same change.
- Since ACCESS-PORTS (owner, 2026-12-16; approved and merged in pull requests #299 and #302): grants become **rules per tenant**. A rule is a source and the VM ports picked for it (its targets: explicit VM ports, never every VM or a port name), one rule per source; all of a tenant's rules and its outbound rules are one generated file, `tf-config/projects/network/access_tenant_<name>.tf`, changed only through a change request. A VM's page lists its exposed ports and the sources that reach each; retiring a VM takes it out of its tenant's rules in a change opened beside the retire, removing a rule left with no target. Today's per-VM files of a tenant's VMs move into its file in one change whose plan only moves and updates in place.

### FR-6.4 Addresses

- A VM is addressed in rules by its DNS name, as an OPNsense host alias, so a new address doesn't break a rule. A legacy network is its OPNsense interface net; a tenant is an alias of its /28, and its rules sit on its own interface (ADR 0021).

### FR-6.5 Egress to OPNsense aliases

- An instance (with tenants, its tenant, ADR 0021) can be allowed outbound to an alias that already exists in OPNsense, on chosen ports and protocol, for example `fastly_public 443/tcp`. The grant is a pass rule from the instance's host alias to that alias, on its network's interface, through a change request like any grant.
- Aliases are made and changed in OPNsense only. The console lists them read-only: the worker reads them with the OPNsense integration (the web app holds no credential) and keeps their names, types and descriptions, leaving out the console's own `opw_` aliases. The console never creates, edits or deletes one.
- Several aliases can be chosen at once, on one port: each gets its own rule, all in one change, and none is added if one is refused. A rule's note is its alias's description, as last synced; it can be edited afterwards. (Owner, 2026-12-23)
- An alias that has gone from OPNsense since the last sync is flagged on every grant that uses it.
- Installing a service, or requesting an instance with one, lists what the tenant can't reach yet for it, and allows what is ticked in the same change: one approval, the rules first. A missing alias is named, never made, and doesn't stop the install. Removing the service leaves its rules. (Owner, 2026-12-27; SERVICE-REACH)

### FR-6.6 Default deny on protected and private (planned)

- The owner's direction (2026-12-06): protected and private get no implicit egress or ingress. Every flow in or out of them is an access grant, an egress grant to an OPNsense alias, or a baseline grant. Public may keep global rules made in OPNsense.
- For tenants ([ADR 0024](decisions/0024-tenant-postures-explicit-egress.md), owner, 2026-12-15): only a public tenant has HTTP and HTTPS out to the internet built in (`modules/tenant`'s `web` rule, 8910), with the block of every private range (8900) before it so that rule reaches only the internet. A public tenant never reaches a private network, whatever the baseline or an outbound rule says (4105; [ADR 0026](decisions/0026-tenant-rails.md), RAILS-WALL). A protected or private tenant's egress is explicit only: each outbound flow is a grant to an OPNsense alias or to another VM's exposed port. Every tenant, whatever its posture, keeps DNS to its gateway, time (NTP, NTS-KE) to its gateway and to anywhere but the tenants' networks, the baseline (`tenant_baseline`), SSH from the management network (`tenant_management`) and the final block, which drops the rest, private ranges included.
- A baseline, also in the network project, keeps what every VM needs: DNS to OPNsense and each family's time source (Debian's pool for `systemd-timesyncd`; Ubuntu's NTS hosts and any bootstrap server, recorded by UBI-SPIKE). The package mirrors images and patching use, the fleet agent's API, and the worker's route to OPNsense's API and GitHub, so the console can't lock itself out, are what every tenant needs as `tenant_baseline` entries or grants (ADR 0024: `tenant_baseline` is empty today, so on a protected or private tenant they are grants).
- Traffic between two VMs on one subnet never reaches OPNsense, so VMs live in tenants with their own VLANs (FR-6.7, ADR 0021, DEC-23); OPNsense is the only enforcement. (OQ-9)
- Switching a network over is a change request whose plan lists every flow that the grants and baseline still allow, and OPNsense's hand-made pass rules for that network are removed by the owner, not by the console.

### FR-6.7 Tenants: one VLAN each (planned)

- A new tenant has one VLAN, one /28, one posture (public, protected or private) and its own Terraform root, per [ADR 0021](decisions/0021-tenants-one-vlan-each.md) and [ADR 0023](decisions/0023-tenants-own-roots-cross-state-moves.md). VMs in one tenant reach each other; every flow between tenants is filtered by OPNsense only. No firewall rules inside VMs or Docker are generated from grants (owner, 2026-12-08).
- Postures are address pools: public `10.28.192.0/20` (VLAN IDs 2801–2899), protected `10.27.192.0/20` (2701–2799), private `10.29.192.0/20` (2901–2999), set in `config/console.yml` (proposed, ADR 0021). Today's public, protected and private /24s are legacy (owner, 2026-12-08 and 2026-12-12), and so are the four legacy tenants on them (FR-S.7): no new VM is made on one, a legacy tenant is never converted to a VLAN (owner, 2026-12-13), and every VM there, console and lb included, moves into a new tenant.
- Creating a tenant takes a name and a posture. It is two change requests and an assignment (ADR 0021 section 5): the first, approved once, makes the ESXi port group and the OPNsense VLAN device and writes the tenant's generated, empty VM root (`tf-config/tenants/<name>/`, state prefix `tenants/<name>`), whose plan shows no changes; the worker then assigns the interface through OPNsense's API (a verified hand step only if the API refuses); the second adds Kea DHCP, the tenant's alias, posture rules and the baseline. It's refused for a name a non-legacy tenant has, a reserved name, or a full posture. One tenant is created at a time. Deleting runs the other way, from any state, once nothing uses the tenant: its rules, then its OPNsense interface, then its VLAN device, port group and VM root. An emptied legacy tenant is deleted with its root in one change (DEC-23).
- Grants come from a tenant, a legacy network or the internet, and go to a VM's exposure. Posture limits on sources ([ADR 0024](decisions/0024-tenant-postures-explicit-egress.md), amending ADR 0021 section 2): public accepts other tenants, legacy networks and the internet; protected accepts other tenants (public ones included) and legacy networks; private accepts only protected tenants, apart from the baseline's management flows. Only public tenants have HTTP and HTTPS out built in; protected and private reach out by grant only (FR-6.6).
- A VM moves into another ready new tenant from its Settings tab, which gives it a new address in that tenant's /28 and keeps its name and DNS name. The move crosses states in one reviewed change, run in order: one apply of the target root's reviewed plan imports the VM and switches its network card to the target's port group; then `removed { destroy = false }` in the source root; then its egress rules move; then a restart and the new address; then its records move with it (owner, 2026-12-13). A half-imported move can be abandoned by a console run the owner starts with a second factor, which removes exactly its import addresses from the target's state, then reverted (DEC-23). The VM is never recreated, and a failed step is resumed from where it stopped (DEC-23). This replaces the in-place move of ADR 0021 section 4. A hand-written instance file is converted to the generated form first, in a pull request whose plan shows no changes. The console's own VM moves by hand with a runbook (owner, 2026-12-12).
- A VM is requested only into a ready new tenant with an address left, from that tenant's page; the form has no network to choose.
- Tenants lists every tenant, new and legacy (a legacy one tagged Legacy, even when a new tenant has its name), a row each: its posture and /28, or for a legacy tenant the legacy /24s its instances are on; its 13 places, running, off or free; what its instances reserve; its public addresses; and the one status that presses most, which leads to where it is acted on. A search and a filter by posture narrow it (TENANTS-LIST-V2, owner, 2026-12-23 and 2026-12-30). The room left in each posture is on Create tenant, and an instance still on a legacy /24 says so, and is moved, on its own page. Each tenant has a page with a health rail and tabs for its VMs, its grants in and out, its changes and runs, and its backups (PROJECT-PAGES, owner, 2026-12-12). A new tenant's page holds Request instance and its Delete; a legacy tenant's page holds only "Move instances out" and, once empty, Delete. A deleted legacy tenant is hidden from Tenants, which lists it under "Show deleted", and its page says when and by which change it was deleted; its runs, changes and audit entries keep its name and Legacy tag, and its empty state object stays in the bucket for the owner to delete by hand (LEGACY-TENANT-DELETE).

### FR-6.8 Cloudflare Tunnel (owner, 2026-12-17)

- Cloudflare Tunnel (cloudflared) is a marketplace app installed on a VM in any tenant, one tunnel per install. Its routes, each a hostname to a VM and port, live in that VM's services file, in any zone the Cloudflare token can edit (owner, 2026-12-29; TUNNEL-ZONES); Ansible renders cloudflared's local configuration from them, and the VM holds only the tunnel's credential (CLOUDFLARE-TUNNEL-SERVICE).
- A route never creates, changes or removes an access rule or exposure: access is managed on the Access tabs as for any VM (owner, 2026-12-17). The tunnel and each route's DNS record are Terraform, generated by the console in the VM's tenant root and changed through a change like any other (owner, 2026-12-17: Terraform is the pattern); the root's Cloudflare token gains Cloudflare Tunnel Edit ([ADR 0003](decisions/0003-web-and-worker-split.md)'s amendment). A hostname that already has a record outside the root is refused until it is removed in Cloudflare, but for one that points to another tunnel: its route takes the record over in place, shown on the change and confirmed by its approval, and removing that route never deletes a record that points elsewhere (TUNNEL-ROUTE-TAKEOVER; proposed 2026-12-23, awaiting the owner).
- An app goes online in one change, from its own instance: its hostname on a tunnel that is there or a new one, its sign-in, and the rules the tunnel needs, under one approval. The sign-in is by email unless None is chosen, and is in place before the hostname. (Owner, 2026-12-28; ONLINE-ONE-CHANGE)
- An instance can be put in maintenance only while a console tunnel routes to it: its hostnames show a static page with a 503, served on the tunnel's instance. It is a button, with no pull request, and is audited. Services runs never turn the app back on. (Owner, 2026-12-22)
- All of the instance's hostnames switch together, to one page kept in the repository. It needs a second factor (FR-S.2) and no approval. (Owner, 2026-12-22) It stays on until it is turned off.
- In the page's place its hostnames can answer with JSON and an HTTP code, for an API: one choice for the whole instance, set when it is turned on and changed while it is on. The codes are 200 and most of 400 to 599, not those Cloudflare replaces. The last JSON is remembered, and browser apps on other hostnames may read it. It is kept on the tunnel's instance and in the console, never in git ([ADR 0001](decisions/0001-git-is-the-source-of-truth.md)'s exception). (Owner, 2026-12-27; MAINTENANCE-JSON)
- A new or changed https route is refused while its app's certificate is one that cloudflared wouldn't take for the public hostname, or while the app doesn't answer, before any DNS record or route moves. An http route, and a route that didn't change, are left alone (TUNNEL-ORIGIN-CERT; proposed 2026-12-29).

### FR-6.9 Cloudflare Access

- **Cloudflare Access** is a marketplace service, installed on the VM whose app the hostnames serve; it installs nothing on the VM and needs no other service. It is generated Terraform in the VM's tenant root (`access_control_<vm>.tf`, through `modules/access_control`), on the Cloudflare provider and token every root already uses, the token gaining **Account › Access: Apps and Policies › Edit** and **Access: Identity Providers › Read** ([ADR 0025](decisions/0025-cloudflare-access-allow-lists.md), approved by the owner on 2026-12-17). It is offered on an instance in a new tenant's root, whose generated `variables.tf` declares the variables it reads. Changes go through the usual pull request, plan, approval and apply.
- A protected hostname has an allow list, the One-time PIN login method (looked up by the worker, never asked) and a session duration; bypass paths are Access applications on more specific paths with a Bypass policy for everyone. A bypass of the whole site (`/`, `/*`, `*`, or any path made only of `/` and `*`) is refused. An allow list's addresses live only in the console's database (ADR 0025, an exception to ADR 0001) and reach Terraform as a sensitive variable at plan and apply, so they are in Terraform state but never in git; saving a list is a plan of main with the new addresses, approved with a second factor (FR-S.2).
- Protecting a hostname that already has an Access application made outside op-works is refused until it is removed in Cloudflare. Drift is the hourly plan's, shown like any drift. Removing protection or a list's last address names what opens to the internet and needs the name typed and a fresh second factor (CLOUDFLARE-ACCESS-SERVICE).

### Access policy acceptance criteria

- [ ] **AC-6.1** Granting a VM on private access to a port on a VM on protected lets it connect, and the pull request shows the rule. Revoking the grant blocks it again. *Built (audit of 2026-12-21, #298): built by ACCESS-POLICIES (pull request #153) and carried into tenant rules by ACCESS-PORTS (#299, #302): each add, edit or removal is a change of `access_tenant_<name>.tf` whose pull request shows the rule (`TenantAccessRequest`, `spec/requests/tenant_access_spec.rb`); applied on the homelab in change #28 (pull request #314). Live check pending: revoking a private-to-protected grant and confirming the traffic is blocked (LEGACY-TENANT-MOVES).*
- [ ] **AC-6.2** A hand-made rule in OPNsense is unchanged after any number of console applies. *Open: the owner records it with the firewall inventory (#276).*
- [ ] **AC-6.3** Retiring a VM removes its exposures and grants, and the network project's next plan shows no changes. *Built (#298): a retire opens, beside it, a change that takes the VM out of its tenant's rules and removes a rule left with no target, and deletes its exposed ports when applied (`RetireRequest`, `spec/models/access_ports_guards_spec.rb`); a legacy VM's access file is deleted the same way (pull request #153). Live check pending: the network project's next plan after a retire shows no changes (LEGACY-TENANT-MOVES).*
- [x] **AC-6.4** Allowing a VM on private egress to an alias made in OPNsense lets it reach the alias's addresses on the granted ports and no others; renaming or deleting the alias in OPNsense flags the grant on the next sync, and the console never changed the alias. *Met (#139): egress rules are `opnsense_firewall_filter.egress` in `modules/tenant_access`, before the tenant's block of the rest; on the homelab tenant shadetree reaches out only through its 10 egress rules to the owner's aliases (`access_tenant_shadetree.tf`); `Runs::AliasSyncJob` marks a vanished alias (`missing_since`) and the Access tab flags its rule; no code writes to OPNsense's alias API.*
- [ ] **AC-6.5** Two VMs in different tenants can't connect until a grant from one tenant to the other's exposure is applied; two VMs of one tenant can, with no rule. *Open: the owner records it on the homelab with a second tenant (#177, `tf-config/test-tenants/check.sh`).*

## 10b. Persistent volumes

The owner asked for these on 2026-12-06, outside the console's phases. See [ADR 0017](decisions/0017-persistent-volumes.md).

### FR-7.1 Volumes

- An instance can have volumes: virtual disks of their own, each with a name and a size in GB, declared in its generated instance file and attached to its VM. Each mounts at `/srv/<name>` by its filesystem label, formatted ext4 only the first time.
- Adding and growing a volume are change requests. A volume is never shrunk. Deleting one is its own change request, with its name typed and a fresh second factor.
- Growing a volume attached to an instance powers the instance off for the grow, which the plan shows and approval confirms; it starts again straight after, and the filesystem grows online. An unattached volume grows with no downtime (owner, 2026-12-20).
- **An instance's disks are changed on its page's Disks tab** (owner, 2026-12-23): its system disk and each volume, with their use, fill dates and the services with data on them, and Grow, Detach, Add volume and Attach volume.
- **Detach** (owner, 2026-12-22, VOLUME-DELETE-ATTACHED) takes a volume off its running instance and keeps its file, unattached, to be attached again or deleted. It needs approval, but no typed name or code. It isn't offered while a service keeps data on the volume, while the instance is off, or on the console's own instance. Nothing is taken off until the volume is unmounted and nothing on the instance holds it. It can be rejected until it is merged; from then on it can only be finished, and other changes in its tenant wait. Only an unattached volume can be deleted.
- **The Disks screen** in the main navigation is the overview: every instance's system disk and every volume, attached or not, with their use and fill dates. An attached disk opens its instance's tab. Only an unattached volume is changed there: attached, grown or deleted (owner, 2026-12-19, ADR 0017 amendment; amended 2026-12-23).

### FR-7.2 Rebuild

- An instance can be rebuilt on the current image: its VM and root disk are replaced, and its volumes, name, size, network, DNS record, grants and services are kept. The services are applied again after first boot.
- A rebuild is a change request whose plan shows the VM replaced and each volume kept. If the instance has a database backup policy, the rebuild takes a backup first and stops if it fails; skipping it takes a second factor (FR-S.2) and is audited.
- The backup is the instance's PostgreSQL backup (pg_dump or pgBackRest); the worker opens the change once it succeeds, holding the instance meanwhile. Data a service keeps on the system disk is listed, and the instance's name typed to confirm losing it. The worker shuts the instance down cleanly before the apply (owner, 2026-12-21, ADR 0017 amendment).
- Each instance has a static MAC address the console assigns, at its request or, for an existing instance, at its first rebuild (when its address may change, that one time), and every rebuild keeps it. It lets in the same keys as a new instance (FR-2.2). Its fleet agent keeps its fleet-cmdb host, re-enrolled (owner, 2026-12-21, ADR 0017 and ADR 0015 amendments).

### FR-7.3 Roles on volumes

- Catalog roles that keep data take a volume input and keep their data on it: postgres first.

### FR-7.4 Retire

- Retiring an instance detaches and keeps its volumes, listed as unattached on the Disks screen. A volume goes on an instance only when attached explicitly, on the Disks screen or in Request instance, and any instance can attach it; otherwise each is deleted on its own (owner, 2026-12-19, ADR 0017 amendment).

### Persistent volume acceptance criteria

- [ ] **AC-7.1** A VM with Postgres on a volume is rebuilt on a newer image, and afterwards Postgres serves the same data with no restore.
- [ ] **AC-7.2** The rebuild's plan replaces only the VM, and the volume's file is unchanged on the datastore.
- [ ] **AC-7.3** A retired instance's volumes stay on the datastore, unattached, and a volume attached to another instance (from the Disks screen or Request instance) is mounted there with its data (owner, 2026-12-19).

## 10c. Ubuntu 26.04 LTS images

The owner asked for these on 2026-12-07, outside the console's phases. See [ADR 0020](decisions/0020-image-families-ubuntu-2604.md), and fleet-cmdb's [ADR 0036](https://github.com/hostilecity/fleet-cmdb/blob/main/docs/decisions/0036-ubuntu-2604-lts.md), which defines the baseline (B1 to B10) the Ubuntu image keeps to.

### FR-8.1 Image families

- **What a family is.** A family is an OS release that images are built for: `debian13` and `ubuntu2604` to start. Each is a row in `config/image_families.yml`, a reviewed file that sets:
  - its label and vSphere guest ID;
  - its Packer template and version prefix;
  - where its ISO and checksums come from;
  - its support end;
  - whether it is enabled;
  - the first fleet agent release that supports it.
- **Per family.** Every image belongs to one family. Promotion, retention, the weekly build and the overdue alert all work per family.
- **No guessing.** The family is stored, never inferred from an image's name, path or guest ID. Existing images and the six existing instances are recorded as `debian13`; an instance imported later by hand shows "Unknown" until the owner sets it.

### FR-8.2 Ubuntu 26.04 LTS image

- **Source and install.** Built from the latest 26.04 point release's live-server ISO. Its SHA-256 comes from `SHA256SUMS`, whose signature is checked against the Ubuntu CD image signing key. The install is unattended by autoinstall, served like the Debian preseed.
- **Layout.** The same as Debian's: one ext4 root partition last on the disk, no swap partition, no LVM, BIOS firmware. Also the same first-boot behaviour: no identity, no accounts, cloud-init from guestinfo, and the root filesystem grown to the disk.
- **fleet-cmdb's baseline.** It keeps to B1 to B10:
  - the GA `linux-generic` kernel;
  - apt sources `resolute`, `-updates` and `-security`, with `main restricted universe` only;
  - no Ubuntu Pro or Livepatch;
  - unattended security upgrades with no automatic reboot;
  - needrestart in list mode;
  - no snapd;
  - AppArmor on.

### FR-8.3 Hardening on both families

- **One role.** The CIS-aligned role is one role on both families, with each distribution's differences in its variables. It does the same things on both: key-only SSH, unattended security updates, the default-deny nftables firewall, auditd and a minimal package set.
- **Ubuntu.** Its references cite the CIS Ubuntu Linux 26.04 LTS benchmark. On Ubuntu it also:
  - removes `ufw`, `snapd`, multipath and iSCSI;
  - turns off Ubuntu's news and release-upgrade prompts;
  - keeps chrony with NTS.

### FR-8.4 Gates per family

- **Same gates, both families.** Every family's builds pass the FR-3.2 gates.
- **Baseline gate.** It checks the booted image against its family's baseline:
  - **Ubuntu:** all of FR-8.2's.
  - **Debian:** its package sources, against fleet-cmdb's `debian-13.yml`.

  A build that fails it never becomes a candidate.

### FR-8.5 Choosing the OS

- **The request.** It starts with the OS, and none is preselected (OQ-14): a request without one is refused. Each enabled family shows its default image, that image's age and the family's support end. It keeps that image if a newer one becomes the default before it is approved. A family with no promoted image or past its support end can't be chosen, and the page says why. A disabled one isn't shown, and a request for it is refused.
- **Fixed for life.** The instance's family is fixed; only one that a person said, because the console didn't know it, can be corrected. A resize keeps it; a rebuild (FR-7.2) stays within it.
- **Where it shows.** The OS appears on the Instances list, which can filter by it, and on each instance's page. From 90 days before its support ends, both say so, and "Needs you" does once per OS (owner, 2026-12-27).

### FR-8.6 The fleet agent per family

- **When it is offered.** Installing the fleet agent is offered only on a family whose first supporting agent release is set and no newer than the release op-works pins. Until then the request page says the agent isn't available for that OS yet.
- **The gate.** The test boot's agent gate runs on every family.

### FR-8.7 Services per family

- **Declared support.** A catalog role declares the families it supports (`platforms`). A services change refuses a role the instance's family isn't listed for.
- **Vendor repositories.** The only vendor repositories are Docker's and PostgreSQL PGDG's, on both families (fleet-cmdb's decision 13).

### FR-8.8 Ubuntu Pro per VM

- **Opt-in.** An Ubuntu VM can be attached to Ubuntu Pro when requested or later, from its page. Only ESM Infra and ESM Apps are enabled; Livepatch stays off, because it needs snapd (owner, 2026-12-08). The images are never attached ([ADR 0022](decisions/0022-ubuntu-pro-per-vm.md)).
- **The token.** An "Ubuntu Pro" integration, sealed to the worker, holds the token and the number of machines op-works may attach. The token never reaches git, a pull request, Terraform state, cloud-init user data or a log.
- **Attach and detach.** The worker attaches over SSH after first boot and adds the ESM security origins to unattended-upgrades. Unticking, retiring or rebuilding detaches. An attach beyond the machine count is refused with the reason.
- **fleet-cmdb.** A paired fleet-cmdb change adds a "Pro attached" variant to its Ubuntu baseline (ESM sources allowed; ESM Infra and Apps only).

### Ubuntu 26.04 LTS images acceptance criteria

- [ ] **AC-8.1** A scheduled Sunday builds a Debian 13 and an Ubuntu 26.04 image, one after the other, and each passes every gate, the baseline gate included.
- [ ] **AC-8.2** A VM requested on Ubuntu 26.04 boots from its family's default image, with its root filesystem grown, its own machine ID and SSH host keys, the person's account from user data, and network on its first interface.
- [ ] **AC-8.3** On that VM, every B1 to B10 check passes. Once fleet-cmdb's agent supports Ubuntu, the VM enrolls, and its Baseline panel in fleet-cmdb shows no deviation and no `baseline_unknown`.
- [ ] **AC-8.4** Promoting an Ubuntu build leaves the Debian default unchanged, and the reverse. Retention applies per family: each family's default, newest build, images in use and images younger than the retention period are kept.
- [ ] **AC-8.5** The Docker and PostgreSQL roles install and pass their checks on an Ubuntu VM. A role that doesn't list `ubuntu2604` is refused there with the reason.
- [ ] **AC-8.6** An Ubuntu VM requested with Ubuntu Pro shows ESM Infra and ESM Apps enabled and nothing else, lists `esm.ubuntu.com` in `apt-cache policy`, and `unattended-upgrade --dry-run --debug` allows the ESM origins (an ESM update installed unattended counts when one is published). Retiring it frees its seat, and no token appears in the repository, the pull request, Terraform state or the run's log. Once fleet-cmdb's agent supports Ubuntu (#381) and its UB-PRO work lands, the host appears there as "Pro attached" with no deviation.

## 11. Non-functional requirements

### NFR-1 Security

- Least privilege per provider: a vSphere role limited to one folder and resource pool (with `Host.Config.Network` only on a separate ESXi account used for tenant port groups, ADR 0021), a Cloudflare token limited to the zones in use (Zone Read, to look a zone up by name, and DNS Edit, DEC-23) and, on their one account, Access: Apps and Policies Edit and Access: Identity Providers Read for Cloudflare Access (ADR 0025), a GitHub credential limited to this repository (contents and pull requests), and a state-bucket account for its prefixes (`projects/` and `tenants/`, DEC-23).
- Only merged commits on `main` reach the worker's apply path; pull-request code from forks never runs on the worker. A change that plans more than one Terraform root (a tenant's first change, ADR 0021; a move between tenants, which plans both VM roots and the network project, DEC-23) gives each root only its own credentials and a directory of its own; both run as the worker's one user, so main's reviewed code is trusted not to read across them, and that risk remains.
- Standard Rails protections: CSRF, strict content security policy, secure cookies, Brakeman and bundler-audit in CI.

### NFR-2 Reliability and recovery

- The console's own database is backed up by its own policy, with a restore test.
- If the console is down, every change can be made by hand from git; `docs/` documents how.
- A worker restart never leaves a run "running": interrupted runs end as failed with the reason.

### NFR-3 Observability

- `/health` reports the database, the worker's last heartbeat, the age of the newest image, and overdue backups.
- Alerts (failed build, failed or overdue backup, drift, expiring credential) go to one configurable channel (email through the existing SES setup to start).
- Errors go to an error tracker (Sentry, ADR 0019) when `SENTRY_DSN` is set: unhandled errors and those the console handles itself, without personal data or exception messages, at most 10 of one kind an hour and 30 a day per process. Off without the setting.

### NFR-4 Maintainability

- CI on every pull request touching `console/`: rubocop, brakeman, bundler-audit, RSpec against PostgreSQL. `terraform fmt -check` and `terraform validate` on `tf-config/`; `ansible-lint` on `ansible/`; `packer validate` on `images/`.
- Behaviour changes update this document, a spec or an ADR in the same pull request.

### NFR-5 Performance

- Pages load in under a second at homelab scale (tens of instances, hundreds of runs).
- A plan for one generated file finishes in under two minutes.

## 12. Open questions

| ID | Question | Blocks |
|---|---|---|
| OQ-1 | Which sizes belong in the catalog, and what host CPU, memory and disk should capacity be set against? | Phase 2 |
| OQ-2 | **Answered 2026-12-06:** Google Cloud Storage, a bucket the owner creates by hand, for database backups only (FR-5.3, DEC-18). | Phase 5 |
| OQ-3 | What retention beyond 30 days plus monthly for a year, if any? | Phase 5 |
| OQ-4 | **Answered.** 2026-11-25: a new `console` VM in the platform project, built from the Packer image. 2026-12-08 (recovery): if the console VM itself fails, the owner re-applies its Terraform by hand from a workstation and restores its database from the Backup bucket, by a runbook (OPS-CONSOLE-RECOVERY, after P5-ACCEPT turns on the console's own backup). | Phase 1 |
| OQ-5 | Which OS do the current VMs run? They declare `debian11_64Guest`, and Debian 11 security support ended on 31 August 2026. **Answered 2026-12-04:** all six run Debian 13. They keep `debian11_64Guest` because this ESXi host lists no Debian 12 or 13 ID, and VMware's guidance is the closest version of the same distribution. The console records the OS on each instance. | Phase 1 |
| OQ-6 | vSphere licensing and API limits for Packer and Terraform were not researched. | Phase 0 |
| OQ-7 | What is the product called? | none |
| OQ-8 | **Answered.** 2026-12-06: `browningluke/opnsense` 0.26.0, pinned, which has filter rules, aliases and port forwards. 2026-12-08: the firewall runs OPNsense 26.7.7, so internet grants can manage port forwards through its destination NAT API, and tenants can assign interfaces through its assignment API (ADR 0021). | ACCESS-POLICIES |
| OQ-9 | **Answered 2026-12-08:** enforced by OPNsense only, never by firewall rules inside VMs or Docker (the images' static nftables baseline stays). Each tenant has its own VLAN and /28 (DEC-23: the former projects are legacy tenants, emptied into new ones), so flows between tenants cross OPNsense; VMs in one tenant reach each other (FR-6.7, ADR 0021). | ACCESS-SEGMENTS |
| OQ-10 | **Answered 2026-12-20** (VOLUMES-SPIKE, #142): yes. On standalone ESXi, `hashicorp/vsphere` creates a standalone `vsphere_virtual_disk` and attaches it beside the OVF deploy in one apply, keeps it at the same unit when the VM is replaced, detaches and keeps it when the VM is destroyed, and deletes it once `prevent_destroy` is removed. It grows one only while the VM is powered off: ESXi locks the file of a running VM's disk, and nothing powers the VM off or on for the grow, so the worker does (owner, 2026-12-20; ADR 0017). A grow that fails still records the new size in state, so the console checks sizes against vSphere's. | VOLUMES-SPIKE |
| OQ-11 | Open: which vSphere guest ID this ESXi host accepts for Ubuntu 26.04 (expected `ubuntu64Guest`). It refuses Debian's newer IDs (OQ-5). | UBI-SPIKE |
| OQ-12 | **Answered 2026-12-08:** keep `minisign` in the Ubuntu image even if it is only in universe; first-boot enrollment needs it, and fleet-cmdb showing its flaws as Pro-only fixes is accepted. | UBI-HARDEN |
| OQ-13 | **Answered 2026-12-08:** Ubuntu VMs keep chrony with Ubuntu's NTS pools. OPNsense allows UDP 123 and TCP 4460 to the hosts UBI-SPIKE records from `/etc/chrony/sources.d` (and any bootstrap server); the baseline grant includes them. Debian VMs keep `systemd-timesyncd`. | UBI-HARDEN |
| OQ-14 | **Answered 2026-12-08:** no default. The request form preselects no OS, and a request (form or API) without one is refused with "Choose an operating system". | UBI-REQUEST |
| OQ-15 | **Answered 2026-12-11** (ACCESS-SEGMENTS-SPIKE, #176): the assignment API assigns a tenant's interface with its address in one call; Kea can't run beside ISC here, so every interface moves to Kea first (DHCP-KEA, owner's choice); protected's uplink runs through a switch that must carry each posture's VLAN range, done for 2701–2799. Earlier (2026-12-08): OPNsense is a separate box running 26.7.7, which has the assignment API; its interfaces use ISC DHCP; the console may create port groups through a separate ESXi account (`op-works-net`, role `op-works-network` with only `Host.Config.Network`, made by the owner); `10.27`, `10.28` and `10.29` are free from `.1.0` onward. | ACCESS-SEGMENTS-SPIKE |

## 13. Build order and definition of done

Phases are gates, not dates: a phase's code starts only after the previous phase's acceptance issue is closed (see [`backlog/config.yml`](backlog/config.yml)). The fleet-cmdb operator API was built in fleet-cmdb (its ADR 0033, merged 2026-12-05) and gated no phase; the console uses it from ADR 0015.

An issue is done when its acceptance criteria pass, CI is green, the docs that describe it are updated in the same pull request, and its mockup (for a screen) was approved first.

## 14. Decisions and traceability

| ID | Decision | ADR |
|---|---|---|
| DEC-01 | Git is the source of truth; the console changes infrastructure only through pull requests | [0001](decisions/0001-git-is-the-source-of-truth.md) |
| DEC-02 | Console stack: Rails 8.1, PostgreSQL, Solid*, Hotwire, Tailwind, in `console/` | [0002](decisions/0002-console-stack.md) |
| DEC-03 | Separate web and worker containers; only the worker holds credentials; catalog-only job types | [0003](decisions/0003-web-and-worker-split.md) |
| DEC-04 | One `vm` module and generated per-instance files; hand-written Terraform is never touched | [0004](decisions/0004-generated-terraform-and-vm-module.md) |
| DEC-05 | Weekly image rebuilt from the Debian 13 ISO with Packer vsphere-iso; fixed disk layout; gated promotion | [0005](decisions/0005-weekly-image-from-iso.md) |
| DEC-06 | Google OAuth allowlist behind Cloudflare Access; TOTP for approvals | [0006](decisions/0006-operator-authentication.md) |
| DEC-07 | restic backups with write-only VM keys and a worker-held prune key; Object Lock later | [0007](decisions/0007-backups-with-restic.md) |
| DEC-08 | The agent is opt-in per VM and needs a fleet-cmdb pre-registration token, which the console now gets through fleet-cmdb's operator API (ADR 0015) | [0008](decisions/0008-agent-enrollment-through-fleet-cmdb.md), [0015](decisions/0015-console-uses-fleet-cmdb-operator-api.md) |
| DEC-09 | Services are Ansible roles with closed input schemas; desired services live in git | [0009](decisions/0009-service-catalog-from-ansible-roles.md) |
| DEC-10 | One Terraform root and state per project (now per tenant, DEC-23); application config lives with the application | [0010](decisions/0010-one-terraform-root-per-project.md) |
| DEC-11 | The console deploys with Kamal: web behind kamal-proxy, worker without a proxy, runs never interrupted | [0011](decisions/0011-console-deploys-with-kamal.md) |
| DEC-16 | Access policies are OPNsense rules the console writes through Terraform, in a network project of its own | [0016](decisions/0016-access-policies-in-opnsense.md) |
| DEC-17 | Persistent volumes are virtual disks an instance owns, mounted at /srv/<name> and kept across rebuilds | [0017](decisions/0017-persistent-volumes.md) |
| DEC-18 | Database backups per instance: pg_dump or pgBackRest, to one Google Cloud Storage bucket; supersedes restic (DEC-07) | [0018](decisions/0018-database-backups.md) |
| DEC-19 | The console's errors go to Sentry when `SENTRY_DSN` is set, without personal data or exception messages, capped per kind | [0019](decisions/0019-sentry-error-reporting.md) |
| DEC-20 | Images come in families; Ubuntu 26.04 LTS is the second, built to fleet-cmdb's baseline | [0020](decisions/0020-image-families-ubuntu-2604.md) |
| DEC-21 | Tenants: each project is one VLAN with one /28, filtered only by OPNsense | [0021](decisions/0021-tenants-one-vlan-each.md) |
| DEC-22 | Ubuntu Pro per VM, ESM only, attached after first boot | [0022](decisions/0022-ubuntu-pro-per-vm.md) |
| DEC-23 | Tenants replace projects, each with its own root; legacy tenants are emptied by cross-state moves; the DNS zone is per VM | [0023](decisions/0023-tenants-own-roots-cross-state-moves.md) |
| DEC-25 | Cloudflare Access as generated Terraform; allow-list addresses in the console's database, passed as a sensitive variable at plan time (proposed) | [0025](decisions/0025-cloudflare-access-allow-lists.md) |
| DEC-26 | A tenant has one to three rails, each its own VLAN, /28 and posture; between them only exposed ports, Public to Protected to Private (owner, 2026-12-28) | [0026](decisions/0026-tenant-rails.md) |
