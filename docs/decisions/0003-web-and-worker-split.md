# ADR 0003: Web and worker split; catalog-only jobs

- Status: Proposed; amended by [ADR 0023](0023-tenants-own-roots-cross-state-moves.md) (2026-12-13): job parameters name a tenant or root, not a project; a move runs inside `apply`; one new job type, `abandon`, for a half-imported move (approved by the owner, 2026-12-13); amended by SERVICE-TABS-POSTGRES (2026-12-16, below, for the owner's approval): the job types `postgres_read`, `postgres_maintenance`, `postgres_upgrade` and `backup_now`, the `replace` mode of `restore`, and an Ansible apply outside a change for a minor upgrade; amended by FLEET-AGENT-SERVICE (2026-12-17, below, for the owner's approval): `fleet_preregister` retired, and the fleet-cmdb credential opened by the Ansible runs that install the agent; amended by CLOUDFLARE-TUNNEL-SERVICE (2026-12-17; approved by the owner, 2026-12-17): the job type `tunnel_read`, and Account › Cloudflare Tunnel › Edit on the Cloudflare integration's token (below); amendment proposed by MOVE-RESTARTS-SERVICES (2026-12-17, for the owner's approval): the job type `services_restart` (below); amended by RUNNER-REGISTRATION-SCOPE (2026-12-19; approved by the owner, 2026-12-19, with its mockups in PR #340; the GitHub App itself is the owner's decision, 2026-12-19): one GitHub App credential, for runner registration now and the infrastructure repository later, and `runner_read` and `runner_restart` covering an install's runners (below); amended by VOLUME-DISKS (2026-12-20; approved by the owner, 2026-12-20): the job type `volumes` (below); amended by VOLUME-DISKS part 4 (owner, 2026-12-21): `volumes` also runs after a request with volumes is applied (below); amended by INSTANCE-REBOOT (2026-12-22, below, for the owner's approval with its build): the job type `reboot`; amended by INSTANCE-POWER (2026-12-26, below; the rules are the owner's, 2026-12-26): the job type `power`; amended by INSTANCE-MAINTENANCE (2026-12-22, below, for the owner's approval with its build): the job type `maintenance`; amended by SERVICE-TABS-DOCKER (2026-12-23, below, for the owner's approval with its build): the job types `docker_read`, `docker_prune` and `container_logs`, and `services_restart`'s container; amended by MADE-PASSWORD (2026-12-28, below; approved by the owner, 2026-12-28, with #661): the web app makes a database password and shows it once
- Decision issue: DEC-03
- Requirements: `FR-S.1`, `FR-S.5`, `FR-1.1`, `AC-1.3`, `NFR-1`

## Context

The console holds the keys to vSphere, Cloudflare, the state bucket, GitHub, the backups and every VM over SSH. It is the most valuable target in the homelab. The part that faces the browser should not hold those keys.

## Decision

- Web and worker run as two containers from one image. The web container has no provider credentials in its environment and cannot decrypt stored ones; only the worker can.
- The worker runs a fixed set of job types (`plan`, `propose`, `apply`, `image_build`, `service_check`, `service_apply`, `backup_apply`, `restore_test`, `integration_check`, `fleet_preregister`, `fleet_retire`) with server-validated, typed parameters. `integration_check` was added by P1-INTEGRATIONS: an integration's connection test must open its credential, which only the worker can do. Its one parameter names a provider from a closed list. `fleet_preregister` and `fleet_retire` were added by [ADR 0015](0015-console-uses-fleet-cmdb-operator-api.md): they open the fleet-cmdb integration's service credential, and take a project and a change request of the matching kind. No job type takes a command line, script, path or free text that reaches a shell.
- The worker is reachable from nothing; it pulls jobs from the database queue.

Rejected: one container for both (a web compromise would expose every credential); running Terraform in GitHub Actions on the self-hosted runner (the runner would need the same credentials, and the console would lose live logs and approval control).

## Consequences

- Credentials are encrypted with a key the web container does not have; the web container stores ciphertext it cannot read. P1-INTEGRATIONS does this with sealed boxes: the web container holds only an X25519 public key, so it can seal a credential an operator saves, and only the worker's private key opens one.
- A spec checks that the web container's configuration contains no provider credential (AC-1.3).
- Adding a job type is a code change with review, never a setting.

## Amendment: the PostgreSQL tab's job types (SERVICE-TABS-POSTGRES, 2026-12-16; for the owner's approval)

The PostgreSQL tab (mockups `docs/mockups/console/services-v3-postgres*.html`, approved in PR #285) reads the server and acts on it. Each action is a worker run in Activity with who started it; the web app still holds no credential, and the worker reaches the VM over SSH with Ansible as for checks. New job types, each with typed parameters only (the console names only what its last read listed; the plays check each name as an identifier again and pass it to SQL only through psql variables, as an identifier with `format('%I')` or as a literal with `:'name'`, never written into the SQL text):

- **`postgres_read`** (tenant, instance): `ansible/postgres_read.yml`, read-only. `psql` runs inside the container as the server's superuser over its local socket, so no password is passed or printed. A session's statement leaves the server with every literal replaced by `$n` (`ansible/sql/postgres_read_server.sql`), and the worker replaces any left again before keeping it. Hourly, and from the tab's Refresh, without confirmation.
- **`postgres_maintenance`** (tenant, instance, action `vacuum`, `reindex` or `terminate`, database, and a schema, table, index, or a session's pid and backend start), only from a read under two hours old: `VACUUM (ANALYZE, VERBOSE)` of a table or a database within 2 hours; `REINDEX ... CONCURRENTLY` of an index or a table's indexes, refused without free disk for one more copy, an invalid copy dropped if it fails; `pg_terminate_backend` of a session the last read listed, matched by pid, database and backend start together (so never a later session given the same pid), only while it is still idle in a transaction. Each is confirmed in its dialog.
- **`postgres_upgrade`** (tenant, instance), with a fresh second factor (purpose `upgrade_postgres`): **an Ansible apply outside a change**, a path beside FR-4.2's "applied after merge". It applies the `postgres` and `backup_agent` roles from main with two role variables only it sets, `postgres_pull` and `backup_agent_rebuild` (each role's `defaults/main.yml`, off by default), which pull `postgres:17` again and rebuild the pgBackRest image on it without the cache, so the container is recreated on the tag's newer minor version. The services file doesn't change, only the image. It runs only while the VM's services are applied as main has them: no services change open, and the last Ansible check in step, under a day old and newer than the apply of the last services change to the VM's file, so the apply carries nothing else. (Amended by [ADR 0006](0006-operator-authentication.md), 2026-12-22: see FR-S.2 for when a new code is needed.)
- **`backup_now`** (tenant, instance): starts the method's backup unit once (`op-works-backup.service` for pg_dump, `op-works-backup-diff.service` for pgBackRest), refused while any backup unit runs, waits for it, then starts a `backup_check`. No confirmation: it only adds a backup.
- **`restore`, mode `replace`** (a new optional parameter; `new` stays the default), with the database's name typed and a fresh second factor (purpose `replace_database`): the copy is made beside the original while the app runs, keeping its objects' grants, and given the original's owner, connection limit, database grants and settings; refused while any backup unit runs, or when the run's deadline no longer leaves time for the backup; then the original's connection limit goes to 0 (every role but superusers refused; its grants untouched) and its sessions end, a full backup of the method in use is taken, and in one transaction the original is renamed `<database>_before_<time>` (kept, refusing connections) and the copy takes its name. A failure before the swap sets the connection limit back and keeps the copy. Its run may take the restore's 5 hours, the backup's 6 and a margin; the worker tells the play its deadline, and the play cuts the app off only when the backup and the swap still fit before it, so the worker never stops it part-way with the app cut off.

The runs table's `job_type` check lists the four new types (migration `20261217010000_add_postgres_tab`).

## Amendment proposed: the GitHub runner's job types (SERVICE-TABS-RUNNER, 2026-12-17; for the owner's approval)

Two job types for a VM's GitHub runner tab, each taking a tenant and an instance name and nothing else, both Ansible limited to that host (as `size_check` and `backup_check`):

- `runner_read`: read-only. `ansible/runner_read.yml` reads the runner's service state, whether a job runs (its `Runner.Worker` process), the runner's own "Running job" lines, its registration, version and work folder; then the GitHub integration's token reads the repository's workflow runs and their jobs (Actions: Read-only, which the integration already needs; no Administration permission). Every 5 minutes for each VM with the runner, and from the tab's Refresh.
- `runner_restart`: confirmed on the tab. `ansible/runner_restart.yml` waits up to 30 minutes for the current job to end, then restarts the runner's service, checking for a job again in the same command, so it doesn't cut a job it can see (one the runner accepts in that instant could still be). A job still running fails the run with nothing restarted. It reads no file in the runner's folder: the service is the one actions.runner.* unit systemd has.

## Amendment proposed: reading the GitHub App's repositories (RUNNER-REGISTRATION-SCOPE, 2026-12-28; for the owner's approval)

One job type, `repository_read`, with no parameters: read-only. It lists the GitHub App's installations and each one's repositories, with a token that has Metadata, read, alone, revoked after, and keeps the names for the runner's dropdowns. Refresh in the runner's dialog starts it. The integration's test does the same listing among its other checks; this one tests nothing and doesn't change what that test said.

## Amendment: the fleet agent's job types (FLEET-AGENT-SERVICE, 2026-12-17; for the owner's approval)

No job type is added. `fleet_preregister` is no longer started (ADR 0015 as amended): its runs stay in history, and the runs table's check still lists it. `service_apply`, `service_install` and `service_check` also open the fleet-cmdb integration's service credential on the worker when it is set up: the first two to get the agent's one-time token when main's services file lists it, all three to read the host's liveness. `fleet_retire` takes an applied retire, or an applied services change that removed the fleet agent, and nothing else.

## Amendment: the Cloudflare Tunnel's read and the token's scope (CLOUDFLARE-TUNNEL-SERVICE, 2026-12-17; approved by the owner, 2026-12-17)

The owner decided on 2026-12-17 that the Cloudflare Tunnel app's Cloudflare-side resources, the tunnel and each route's DNS record, are Terraform in the VM's tenant root, generated by the console and changed through the normal change flow ("TF is the pattern we are building on"; spec `docs/backlog/specs/cloudflare-tunnel-service.md`, mockups `docs/mockups/console/services-v3-tunnel*.html`). The worker makes no Cloudflare API call of its own for them, and the web app still holds no provider credential.

- **The token.** The roots' existing Cloudflare credential, the Cloudflare integration's token the worker passes as `TF_VAR_cloudflare_api_token` (ADR 0012), keeps Zone › Zone › Read and Zone › DNS › Edit on its zones and gains **Account › Cloudflare Tunnel › Edit** on the one account, so Terraform can create and destroy tunnels. The integration's check proves it. One Cloudflare token for every root, with the union of what the console's Cloudflare features need: Zone › Zone › Read and Zone › DNS › Edit on its zones (VM-DNS-ZONE), Account › Cloudflare Tunnel › Edit (CLOUDFLARE-TUNNEL-SERVICE, ADR 0003's amendment), and Account › Access: Apps and Policies › Edit and Account › Access: Identity Providers › Read (CLOUDFLARE-ACCESS-SERVICE, ADR 0025). The change's plan run also uses it, read-only, to look a new route's hostname up before planning.
- **One job type,** `tunnel_read` (tenant, instance): read-only, over SSH, cloudflared's metrics on `127.0.0.1` and the unit's journal, redacted on the worker and kept off `run_log_lines`. Every 5 minutes and from Refresh. A route's DNS state comes from the root's plans, not from this read.
- **The tunnel credential** is a sensitive output of the root: the worker reads it for each Ansible run that needs it and passes it in the environment, as it does other secrets for plays. It is in the root's state, which is never committed or logged.
- **As built (#324):** `tunnel_read` is a fixed job type with a tenant and an instance only; `ansible/tunnel_read.yml` fetches its report into the run's workspace instead of printing it. The tunnel's changes run in the existing `service_propose` and `service_apply` job types, which open the root's Terraform credentials (vSphere, Cloudflare, the state bucket) only for a change that writes or deletes a tunnel file. Since TUNNEL-REBUILD (#430), `service_apply` and `service_install` on an instance with the tunnel also open the state bucket's key, and no other of them, to read the tunnel's credential. The integration's check records the zones' account and lists its tunnels, which proves the permission's read; only creating a tunnel would prove Edit itself, and a check creates nothing.

## Amendment: a route takes over another tunnel's record (TUNNEL-ROUTE-TAKEOVER, 2026-12-23; approved by the owner, 2026-12-24)

No job type and no permission is added. The worker's read-only lookup of a route's hostname in Cloudflare now also decides what the change does: a proxied CNAME to another tunnel is taken over, and any other record still refuses the change. It asks again before the merge and just before the apply, because Terraform's import reads a record's target back as unset, so no plan can say that it changed. Terraform still makes every write. The Cloudflare integration's check also lists the zones' hostnames that go through a tunnel, for Add route's hint. The web app still holds no credential.

## Amendment proposed: restarting a VM's services (MOVE-RESTARTS-SERVICES, 2026-12-17; for the owner's approval)

One job type, `services_restart` (tenant, instance), Ansible limited to that host, as `runner_restart`. It is started by the worker when a move of a VM whose services file lists docker is done (a follow-up run, not a move step: the move stays done whatever it does), and from the Services tab's **Restart services**, or its page's **Retry**, by an operator. `ansible/services_restart.yml` waits up to 30 minutes for a runner job (a `Runner.Worker` process), then stops the VM's long-lived containers in reverse order, restarts `docker.service`, checks dockerd is active, starts the containers in order (dependencies, apps, kamal-proxy last) and checks each one's upstream resolvers. It takes no command, name or path from the browser. It is never offered for the console's own VM, whose Docker runs the worker.

It also opens the vSphere integration's credential on the worker, read-only, to read the address the VM's guest tools report: for a VM in a tenant with a pool, the run connects there (refused outside the pool), with the inventory's name as SSH's host key alias, since the DNS record can still hold the VM's old address for its time to live after a move. The connection is still the worker's own extra variables; an inventory that sets an `ansible_` variable is still refused.

## Amendment: the GitHub App for runner registration (RUNNER-REGISTRATION-SCOPE, 2026-12-19; approved by the owner, 2026-12-19)

A GitHub runner install registers a count of runners to one organization or one repository ([spec](../backlog/specs/runner-registration-scope.md)). That needs a credential the fine-grained token can't be: one that reaches several accounts and mints runner tokens.

- **One GitHub App integration** (owner's decision, 2026-12-19): the console's GitHub integration, configured in Settings › Integrations, its private key sealed like every credential and opened only by the worker. Here it registers runners and fills the dropdowns; replacing the fine-grained token for the infrastructure repository's work (clone, push, pull requests, CI reads) is a separate, later step (GITHUB-APP-REPLACES-TOKEN). The app's permissions: Contents and Pull requests, Read and write, Actions, Read, and Metadata, Read, on the infrastructure repository (whichever repository the operator configures); Organization › Self-hosted runners, Read and write, for organization runners; Repository › Administration, Read and write, for repository runners (GitHub requires it, so the app is installed only on repositories that will be registered).
- **Narrowed tokens.** The worker mints an installation token for each use, narrowed to that use's repositories and permissions: a runner registration gets only Self-hosted runners for its one organization, or Administration for its one repository.
- **`integration_check`** for it lists the app's installations and their repositories and stores the logins, account types, repository names and granted permissions, nothing secret, so the web app's dropdowns never call GitHub.
- **Registration and removal tokens** are minted by the worker during the services apply that installs, changes or removes the runner, one per runner, and passed to the play through the environment under `no_log`; never on a command line, in git, a log, Activity or the database.
- **`runner_read`** (same parameters) reads every runner service of the install, and jobs for the install's target: one repository's runs, or the runs of the repositories the installation sees in the organization. **`runner_restart`** (same parameters) restarts each of the install's runners after its own job.
- No new job type.
- As built (#341): saving the GitHub App integration needs a code typed for that save (a fresh second factor), as its key reaches every account the app is installed on. Every apply whose services file lists the runner mints registration tokens (best effort unless it changes the runner); only a change of the runner, or Check and approve's apply of main, mints removal tokens, best effort, so Remove is always possible. All are minted before any play. Tokens reach `config.sh` on stdin, never a command line. Removing the runner plays `github_runner_remove.yml` in the services apply before the services; once the role has run, finished or not, the worker deletes, through the API, any runner of the install's names left on a target it no longer belongs to.
- As built (GITHUB-APP-REPLACES-TOKEN, #342): the fine-grained token integration, its check and its expiry are gone, and the GitHub App does the infrastructure repository's work. The repository is the integration's Infrastructure repository setting. Each use gets an installation token minted for it, narrowed to that repository alone: Contents, Read, for a clone or fetch; Contents and Pull requests, Read and write, for a push and for each pull request call that writes (open, update, close, comment, merge) or lists the open ones; Pull requests, Read, for reading one; Actions and Metadata, Read, for CI reads. A commit reaches no remote and gets no token. Git gets its token as an HTTP header in the environment; every token is masked in the run's log before it is used, and revoked, best effort, once its use is over. The infrastructure repository is bound into the private key's sealed box, as a destination: changing it needs the key typed again, and a key saved before this change must be saved once more. The integration's test also mints a token for the infrastructure repository with those permissions, reads Infra CI's workflow runs with it, and revokes it. A migration records an audit entry, as the system, for the token integration's credential, deletes its row with its sealed token, resolves its open alerts, and drops the provider from the allowed list; its runs and earlier audit entries stay.

## Amendment: the volumes step (VOLUME-DISKS, 2026-12-20; approved by the owner, 2026-12-20)

One job type, `volumes` (tenant, instance), Ansible limited to that host, as `runner_restart`. ADR 0017's amendment (owner, 2026-12-19) has an Ansible step format a blank volume and mount it after the apply; this is that step. The worker starts it once an Add or an Attach of a volume is applied, once a request of an instance with volumes is applied (owner, 2026-12-21: first boot's cloud-init mounts them, and this run shows in the console whether it did, waiting for the instance and for cloud-init first), from a failed run's Retry, and after a Grow that left its instance off (owner, 2026-12-21: once by the first plan that sees the instance running again, and from Disks' Grow filesystem). `ansible/volumes.yml` runs the `volumes` role for the instance's volumes, which the inventory reads from its instance file (name and SCSI unit only): it formats a disk only when it has no filesystem or partition-table signature and no partitions, mounts it by label at `/srv/<name>` with `nofail`, and grows its filesystem to its disk. It takes no command, name or path from the browser.

## Amendment: rebooting an instance (INSTANCE-REBOOT, 2026-12-22; for the owner's approval)

One job type:

> `reboot` (tenant, instance, look_only): opens the vSphere credential, and Instance access when set up. Asks the guest to restart and waits until it is back. Never for the console's own instance.

## Amendment: stopping and starting an instance (INSTANCE-POWER, 2026-12-26)

One job type:

> `power` (tenant, instance, turn, look_only, change_request): opens the vSphere credential, and Instance access when set up. `turn` is `off` or `on`. Asks the guest to shut down, or turns the instance on, and waits until it has. It never cuts power. Never for the console's own instance. With `change_request`, the worker starts it itself, to stop an instance again that the change's apply found off.

## Amendment: maintenance mode (INSTANCE-MAINTENANCE, 2026-12-22; for the owner's approval)

One job type:

> `maintenance` (tenant, instance, app, turn): Ansible limited to the tunnel's instance. Turns the maintenance page on or off for one app's instance (`app`) there. It applies nothing from main but the page and its unit.

With MAINTENANCE-JSON (the owner approved keeping the JSON out of git on 2026-12-27; the wording is the build's) it also changes what visitors get while it is on. The JSON and its code are kept with the run from the press, and aren't parameters.

## Amendment: the Docker tab (SERVICE-TABS-DOCKER, 2026-12-23; for the owner's approval)

Three job types, and one parameter:

> `docker_read` (tenant, instance): read-only Ansible limited to that host, hourly and from Refresh. A script on the instance picks the fields, so no container's environment, command or label leaves it. Then asks Docker Hub or ghcr.io, without signing in, whether a public image's tag has a newer build.
>
> `docker_prune` (tenant, instance): removes the images no container uses. Not while a GitHub job runs there, and never on the console's own instance.
>
> `container_logs` (tenant, instance, container, lines, ask): one fixed command over SSH for a container's last lines. What it reads goes, sealed, to the one request that asked (`ask`, that request's public key), and is kept nowhere in a readable form. The run records how many lines, never a line.
>
> `services_restart` also takes `container`: that one alone, without Docker. Its name is checked against the last read and again on the instance.

## Amendment: detaching a volume (VOLUME-DELETE-ATTACHED, 2026-12-22; approved by the owner, 2026-12-23)

The owner decided that the console detaches a volume ("the console detaches for you", 2026-12-22); he approved the permission below, which counts for every VM on the host, on 2026-12-23 ([the spec](../backlog/specs/volume-delete-attached.md)).

- **No new job type.** A Detach runs in `propose` and `apply`, as a volume's Grow and Delete do, and its Reject in `pull_close`. A propose run that tries it again signs in to the instance, with the instance access key, only to mount the volume again when an earlier run left it unmounted.
- **One more privilege on the VM account:** `VirtualMachine.Config.RemoveDisk` (Virtual machine › Change Configuration › Remove disk). A standalone ESXi host has no folders to limit it to, so it covers every VM on the host. The worker sends one kind of request with it: the removal of a volume's own disk, found by its exact file on the approved VM, with no file operation. The integration's Test checks for it and names it.
- The web app still holds no credential, and only shows what the last Test found.

## Amendment: the system disk's step (SYSTEM-DISK-GROW, 2026-12-23; for the owner's approval)

One job type:

> `system_disk` (tenant, instance): Ansible limited to that host, after a Grow of its system disk is applied, and from Grow filesystem and Try again. Grows the root partition and filesystem online. A swap partition in the way becomes a swap file. It restarts nothing, so the console's own instance is allowed.

The apply of such a Grow also reads the disk's layout over Ansible before its merge, with the Instance access credential, when that is set up. The daily `size_check` reads it too. Both change nothing.

## Amendment: a password the console makes (MADE-PASSWORD, 2026-12-28; approved by the owner, 2026-12-28, with #661)

Installing PostgreSQL, from an instance's Services tab or with a new instance, can make the app user's password in place of naming a saved secret ([spec](../backlog/specs/made-password.md)).

- **The web app makes it** and seals it to the worker's key at once, as it does a secret that somebody types. It can't open it again. It has the value for the one request that saves it, as it has a typed one today.
- **It is shown once,** in the answer to that request, because the app needs its own copy (ADR 0010). It is in no address, flash, session, cookie, log, audit event, change or pull request, and the page is in no cache.
- **It asks for a code** as saving a secret in Settings does: the same purpose, `change_service_secret`.
- **Nothing else changes.** The web app still holds no provider credential, the worker alone opens a secret, and there is no new job type. The worker never sends a secret back.

## Amendment: SSH keys on instances that exist (SSH-KEYS, 2026-12-28; the owner approved the spec with #690)

One job type:

> `ssh_keys` (tenant, change_request): Ansible limited to one of the tenant's instances after another. Adds the public keys that main lists, the console's own and the instance's own deploy key to the admin user's `authorized_keys`, on each instance that isn't known to have its deploy key. In the same write it takes off the deploy keys that main says were taken off that instance, the keys that main says were taken off every instance, one whose removal was asked for with a code, and nothing else. `change_request` is the change that approved it.

- **Only a key approved for the instances that exist,** by the approval that names them or with a code in the instance's Settings, and only while main has that very key.
- **It undoes itself.** Each instance first sets an undo, for 2 minutes and for its next start. Only a sign-in by a new connection, with the console's key alone, calls that off. From a file that someone edited meanwhile, the undo only takes out what the console added.
- **It asks before each instance whether the key is still that one,** and a key can't be replaced while the run is under way.
- It restarts nothing, so the console's own instance is allowed.
- The worker starts it itself after such an approval, once a day, and after a start from the console, for the instances that still wait.

And one that only reads:

> `ssh_keys_read` (tenant): read-only Ansible limited to one of the tenant's instances after another. Reads which public keys sign in to the admin user, by fingerprint and comment. Once a day, and from Settings, SSH keys. The script goes in by its standard input, so nothing is left on the instance.

And one that rotates the console's own key:

> `console_key` (no parameters): with a rotation of the console's key under way, read-only Ansible limited to one instance after another, signed in with the new key alone and by a connection of its own. Once that worked on all, the new key becomes Instance access's.

- **The worker makes the pair,** in the run that opens the change. The private half is sealed to the worker in the console's database. The web app, git and the logs never have it.
- **The old private half stays sealed beside it** until a backup of the console's database, taken after the switch, has passed its check, and the old key is off main and off every instance that is on.
- **Instance access can't be changed meanwhile.**
- Everything else of a rotation is work of the job types above. Each step is recorded, and what is next is started again every 5 minutes.
