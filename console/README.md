# Homelab Cloud console

The Rails app that manages the homelab's VMs (Terraform), services (Ansible) and hardened images (Packer). Requirements, decisions and the approved mockups are in [`../docs/`](../docs/); how work is run is in [`../AGENTS.md`](../AGENTS.md). Stack: Rails 8.1, PostgreSQL, Solid Queue, Solid Cache and Solid Cable, Hotwire, Tailwind, RSpec ([ADR 0002](../docs/decisions/0002-console-stack.md)).

## Setup

Ruby 3.4.13 (`.ruby-version`) and PostgreSQL. `config/database.yml` sets no host or user, so libpq's environment (`PGHOST`, `PGUSER`, `PGPASSWORD`) or your local socket decides.

```sh
cd console
bin/setup          # gems, databases, then starts bin/dev (web on :3000, Tailwind watcher)
bin/ci             # rubocop, bundler-audit, importmap audit, brakeman, RSpec at 100% line coverage
```

## What is here (Phase 1, P1-APP)

- The console's layout from the approved mockups (FR-S.6): top bar with the bell and the account menu (TOPBAR-BELL; no tenant picker: each list filters by tenant, FR-S.7), the left navigation (a scrolling row at phone width), page headers with text actions, and status shown as an icon plus words (`ApplicationHelper#status`).
- The six areas, each with an empty state that names the phase that fills it.
- A strict content security policy: same-origin only, no inline scripts or event handlers, no web fonts (NFR-1).
- Tenants are rows in the `tenants` table (TENANT-RENAME, ADR 0023): the legacy tenants, keyed `legacy/<name>`, keep their roots at `tf-config/projects/<name>/`; a new tenant's root is `tf-config/tenants/<name>/`. `config/console.yml` no longer lists them, and the boot check refuses a leftover `projects:` key. `db/seeds.rb` makes the legacy rows once, for the legacy roots still in the checkout (all four in the image), and an emptied legacy tenant deleted from its page keeps its row, marked deleted (LEGACY-TENANT-DELETE).
- Image families (Debian 13, Ubuntu 26.04) are in `config/image_families.yml` (ADR 0020). Enable a family only once its template is in `images/` and its builds pass their gates; the console refuses at boot to enable a family it can't build yet.

## Ready for Kamal (ADR 0011)

- `Dockerfile`: runs as uid 1000 with code and gems owned by root, so the root file system can be read-only; Puma listens on plain HTTP port 3000. The entrypoint runs `db:prepare` for the web role only.
- `config/deploy.yml`: the `web` role (behind kamal-proxy, health check `/up`) and the `worker` role (`bin/jobs`, no proxy, no published port, its own data volume), both with the same hardening flags. Settings come from the environment and secrets from `.kamal/secrets`; nothing in either file is a value.
- In production the app answers only on `APP_HOST` and `ORIGIN_HOST`, except `/up`, which kamal-proxy checks on the container's own address; it refuses to boot without `APP_HOST`. `TRUSTED_PROXIES` lists the two hops allowed to name the visitor's address: the kamal network's subnet and the tunnel connector's address on `lb` (`lib/trusted_proxies.rb`).
- The deploy itself, `/health` and the pause around running applies are P1-DEPLOY (#22).

## Sign-in and the second factor (P1-ACCESS)

Operators sign in with Google against an allowlist; there are no passwords or sign-up. Every route needs a signed-in operator except sign-in, the OAuth callback and `/up` (`spec/requests/access_spec.rb`). Approvals and a few other actions need a code from an authenticator app, checked on the server in the action's own request (`require_second_factor`). One accepted code lasts 8 hours in that session; the actions in `SecondFactors::ALWAYS_ASKED` need a new one every time. A form that needs one is marked `second_factor: true` and has no code box: the dialog in the layout asks (`second_factor_controller.js`), and without JavaScript the refused page does. Sessions end after 2 hours idle, which a page refreshing itself doesn't prevent, or 12 hours. 5 wrong codes lock approvals for 15 minutes.

On the console VM:

```sh
bin/rails operators:allow EMAIL=you@example.com     # the first operator; also operators:list, operators:disallow
bin/rails second_factor:reset EMAIL=you@example.com # a lost authenticator and lost recovery codes; never from the web
```

The `web` role needs `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` and `SECOND_FACTOR_KEY` (`openssl rand -hex 32`; it encrypts the authenticator keys, so losing it means resetting every operator). The worker runs with `CONSOLE_ROLE=worker` and has none of them. Tests never contact Google. In development without `GOOGLE_CLIENT_ID`, "Sign in with Google" signs you in locally as `DEV_OPERATOR_EMAIL` (default `dev@example.com`) after `bin/rails operators:allow EMAIL=dev@example.com`; set real Google credentials to sign in with Google instead.

## Audit log (P1-AUDIT)

`Audit.record` is the only way to write the append-only log (`app/models/audit.rb`). Call it inside the transaction that makes the change. Name secrets in `secrets:`, never in `changes:`. The database refuses UPDATE, DELETE and TRUNCATE on `audit_events` (`db/triggers`). Operators read it under Activity → Audit log.

## Runs and the worker (P1-RUNS)

Every change is a run of one of the job types in `Runs.job_classes` (`plan`, `propose`, `apply`, `image_build`, `service_check`, `service_apply`, `backup_apply`, `restore_test`, `integration_check`, `fleet_preregister`, `fleet_retire`), started only through `Runs.start!` with typed parameters and executed by the worker (`bin/jobs`). Each job type's work arrives with its own issue; until then it is refused before anything is queued. Logs are kept in `run_log_lines` with every injected secret masked, and stream live on the run's page. A run whose worker stops is ended as `interrupted` within about two minutes.

## Integrations (P1-INTEGRATIONS)

Settings → Integrations holds one integration per provider: ESXi host, GitHub, Cloudflare, state bucket and Fleet Security. Credentials are sealed to the worker. Both roles need `CREDENTIALS_PUBLIC_KEY`, and only the worker gets `CREDENTIALS_PRIVATE_KEY`: make a pair with `bin/rails credentials:keypair`. A web container started with the private key refuses to boot. Development and test use a fixed example pair that protects nothing. Saving needs an authenticator code and starts a connection test on the worker (`integration_check`). Specs stub every provider request with WebMock, and no spec reaches a real host.

### Fleet Security (ADR 0015)

The worker pre-registers a host when it installs the fleet agent, and retires it when the agent is removed or the VM retired, through Fleet Security's operator API (its ADR 0033; contract in Fleet Security's `docs/api/operator/`). It uses the Fleet Security integration, nothing in the environment: the worker's environment holds only `CREDENTIALS_PRIVATE_KEY`, which opens it.

- **API address:** Fleet Security's private agent hostname, `https://` (for example `https://fleet.example.lan`). Never the public dashboard name: Fleet Security serves the operator API on the agent hostname alone, and the console refuses an address on the public dashboard address's host, when saved and again on the worker. Pin its certificate if the console doesn't trust it.
- **Public dashboard address** (owner, 2026-12-17; it was `fleet_cmdb_dashboard_url` in `config/console.yml`): Fleet Security's public dashboard name, `https://` with no path (for example `https://fleet.example.com`), where "Open in Fleet Security" links go. Required: an integration saved without it isn't set up, and the console neither pre-registers nor retires hosts until it is added.
- **Releases:** the fleet agent's release is chosen when it is installed, from those Fleet Security serves, the latest by default (`Integrations::FleetReleases`: Fleet Security's `agent-v` tags on GitHub, kept to those its agent API serves, with no credential). The install is refused while they can't be read. Fleet Security's rollouts upgrade and roll back enrolled agents.
- **Service credential:** create it in Fleet Security (Settings, Service credentials, with a second factor) with the scopes `hosts:read`, `hosts:preregister`, `hosts:retire` and `hosts:reenroll`, and nothing else; Fleet Security shows it once. Save it here. The connection test proves it holds those four, without writing anything, and names any that is missing. `hosts:reenroll` is high risk: the owner accepted it on 2026-12-21 so that a rebuilt instance's fleet agent keeps its host (ADR 0015 as amended).
- **Expiry and rotation:** Fleet Security asks for an expiry (90 days, 1 year or never) and warns 14 days ahead. To rotate, use "Replace" in Fleet Security, not a new credential: the replacement keeps the same scopes and the hosts the console pre-registered, and the old secret stops working at once. Save the new one here straight away. Until then both job types fail with "Fleet Security refused the console's service credential".
- **Wrong scopes:** Replace can't change them. Only a new credential can, and a new credential doesn't manage the hosts the console pre-registered with the old one: their retires come back "retire it in Fleet Security yourself", and a pending host from a rejected request can't be reused. Retire those by hand in Fleet Security.
- **Connection test:** it spends three of Fleet Security's ten writes a minute on its scope probes (they change nothing), so don't test just before requesting a VM.
- **Hosts it can't touch:** Fleet Security lets the console act only on hosts it pre-registered. A VM enrolled by hand, or with a token pasted before ADR 0015, is retired in Fleet Security by hand; the change's page says so and links to it.
- **Pending hosts:** a rejected request leaves its pending host in Fleet Security, which counts toward the credential's cap (25 by default). Retire it there, or request the same name again to reuse it.

## Deploy (P1-DEPLOY)

`.github/workflows/deploy.yml` deploys with Kamal once Console CI has passed on main's newest commit, if `console/` changed since the last deployment. A re-run of an earlier run is the rollback. `/health` reports the database, the worker's heartbeat and a deploy's pause. `bin/deploy-pause` pauses runs during a deploy: a step of the workflow waits up to 30 minutes for a running apply, image build or restore, then the deploy is refused.

One-time setup, in this order:

1. Create the VM by hand, with `tf-config/bin/tf`: in its `instance_console.tf`, give `modules/vm` an image (`ovf_path`) and `modules/cloud-init`'s `guestinfo` for this first apply only: the worker can't see an image on your laptop. Any instance file the console wrote from an image shows the lines.
2. Run the Ansible playbook with `CONSOLE_DB_PASSWORD` set. It installs Docker and PostgreSQL, and creates the `kamal` network with the subnet `172.30.9.0/24`.
3. In GitHub, create the protected environment `console`. Its deployment branches must be `main` only, so a manual run from another branch can't use a changed copy of the workflow. Give it:
   - **variables:** `DEPLOY_HOST`, `DEPLOY_USER`, `DEPLOY_KNOWN_HOSTS`, `APP_HOST`, `ORIGIN_HOST`, `TRUSTED_PROXIES` (`172.30.9.0/24` plus lb's LAN address), `GOOGLE_CLIENT_ID`, `CREDENTIALS_PUBLIC_KEY`, and for alerts `SMTP_ADDRESS`, `SMTP_USERNAME`, `MAIL_FROM` and `ALERT_EMAIL`. Optional: `WORKER_STOP_TIMEOUT` (seconds, 3 hours by default), `DB_HOST`, `DB_NAME`, `DB_USER`. For image builds (P3-BUILD): `IMAGE_BUILD_HTTP`, a private LAN address of the console host and a free port of 1024 or above (for example `192.168.1.10:8800`). The ESXi network must be able to reach it. It turns on the `preseed` accessory (busybox httpd), which serves only the `console_preseed` volume, read-only, on that address alone. The Deploy workflow starts it when it isn't up on that address, so setting the variable and deploying is all it takes; a running one is left alone. The worker writes each build's preseed there under a random name and removes it when the build ends. It holds only a crypt hash of the build user's password. `IMAGE_BUILD_NETWORK`, optional: the ESXi port group builds and test boots go on, such as a tenant's `t_images`; the legacy Protected Network without it (`docs/runbooks/image-tenant.md`).
   - **secrets:** `SSH_PRIVATE_KEY`, `TLS_CERT` and `TLS_KEY` (the Cloudflare Origin CA certificate for `ORIGIN_HOST`), `SECRET_KEY_BASE`, `DATABASE_PASSWORD` (the same as `CONSOLE_DB_PASSWORD`), `GOOGLE_CLIENT_SECRET`, `SECOND_FACTOR_KEY`, `DEPLOY_TOKEN` (`openssl rand -hex 32`), `CREDENTIALS_PRIVATE_KEY` and `SMTP_PASSWORD`; optionally `SENTRY_DSN`, the Sentry project's DSN, which turns error reporting on for both roles (ADR 0019).
4. Point the tunnel's public hostname (`APP_HOST`, behind Access) at `https://ORIGIN_HOST`.

The first deploy warns that no console answered the pause: there is none yet. To deploy without pausing runs, choose Run workflow with "skip pause"; a run that is applying may be cut off. Run `bin/rails operators:allow EMAIL=…` in the web container once to let the first operator in.

**A run that never ends.** If the worker is down while web is up, a run it was doing can stay "running", and every deploy waits and is refused. Cancel any deploy that is waiting, then choose Run workflow with "skip pause".

**Before a rollback past Request instance's steps (#443).** The releases before it refuse a catalog entry with a `summary`: once a plan has recorded one, they have no service catalog at all, and can't record it again while the lines are on main. Revert the pull request that adds the `summary` lines to `ansible/roles/*/meta/console.yml` first, and let a plan of main record the catalog without them, then roll back. If the rollback can't wait, do the same right after it: Refresh on Instances records the catalog again.

**After a rollback past the 8-hour codes (#416).** A release from before them doesn't know the column that says until when a code counts. If an authenticator is replaced or reset while it runs, codes accepted from the old one count again once the newer release is back. So after a rollback, end every session before you deploy forward again. On the console instance: `bin/rails runner 'OperatorSession.where(revoked_at: nil).find_each(&:revoke!)'`. Everyone then signs in again.

**A newer kamal-proxy.** Kamal refuses to deploy to an older kamal-proxy than it needs. So Deploy replaces one older than `version` in `config/deploy.yml` before it deploys, and the console is away for some seconds. If that is cut off, the console stays down:

- **Forward:** run Deploy again. It replaces the old one whether it runs or is stopped. If it still fails, SSH to the console instance, run `docker rm -f kamal-proxy`, then run Deploy again.
- **Back, at once:** on the console instance, `docker start kamal-proxy`, when `docker ps -a` still shows the old one there, stopped.
- **The pause first:** with kamal-proxy down, Deploy goes on without asking the console to pause its runs. If it stops with "couldn't reach the console" instead (TLS, or no answer in time), run it by hand with "skip pause", once you know that no run is going.

The certificate and key are files on the instance and the routes are in the `kamal-proxy-config` volume, so none of this loses them.

**A deploy lock left behind.** Kamal holds a lock on the VM while it deploys. If a deploy is cancelled, the workflow releases the lock that run took. If that fails (its clean-up is cut off, or the runner stops), the next deploy says "Deploy lock found". Check that no Deploy run is going, then remove it on the VM: `ssh DEPLOY_USER@DEPLOY_HOST 'rm -r ~/.kamal/lock-console'`. From a computer with Kamal and the deploy settings, `kamal lock status` shows whose it is and `kamal lock release` does the same.

## CI

`.github/workflows/console-ci-full.yml` runs `bin/ci` against PostgreSQL on GitHub-hosted runners for every change that touches `console/`, renders `config/deploy.yml` with dummy settings (`kamal config`), builds the image, and runs the web and worker containers with the options Kamal renders for each role (`bin/kamal-docker-flags`) to check `/up`, host checks, HSTS and that the worker stays up. `spec/config/deploy_spec.rb` checks the roles themselves: hardening, the proxy, volumes, the origin and secrets. Actions are pinned to commit SHAs and updated by Dependabot. Branch protection requires its "Console CI" job: it always reports, and passes when `console/` did not change.

**A pull request that changes only what the console generates** for instances and tenants has all its checks in one job of each of `console-ci.yml` and `infra-ci.yml`, which is itself the required "Console CI" and "Infra CI" (owner, 2026-12-29). The full workflows don't start for it. GitHub goes by the changed files, and so does `bin/ci-scope`, whose list (`GENERATED`) the full workflows leave out. The one-job workflows start for any file in the folders that the console writes (`STARTS`), since it waits for their runs before it merges a change of its own. When both start, as for a legacy tenant's deletion or a change by hand in those folders, the one job waits for the full workflow and says what it said (`bin/ci-full-result`). If the full one failed and was run again, run the one job again after it. The steps that both have are in `.github/actions/`. A push to main always has the full workflows, and Deploy goes by theirs.

The specs run in four jobs at once: `CI_PART=2/4 bin/ci` runs a part, and `bin/ci` alone still runs everything. `bin/ci-specs` splits the files by how long they take (`config/ci_spec_seconds.yml`), then checks that the parts ran every spec file and, together, every line. When one part takes much longer than the others, paste the list that the "bin/ci" job prints into that file.

`bin/ci-scope` decides what each run needs. A Terraform or Ansible change doesn't run the full suite, on a pull request or on main (owner, 2026-12-22). On main it compares with the last commit whose full suite passed, so a console change whose run failed or was superseded is still tested before anything deploys. A change to a file outside `console/` that a few specs read (instance files, Terraform fixtures, SQL) runs just those specs: `SPECS` there lists them, and `spec/bin/ci_scope_spec.rb` fails when a spec's source reads a file there that nothing watches, or reads one in a way it can't follow until its `READS` says what. It checks the specs' source, not what `app/` or `lib/` reads outside `console/` while they run.
