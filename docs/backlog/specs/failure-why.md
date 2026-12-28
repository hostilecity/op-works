# FAILURE-WHY: a failure says why, in plain words

Implementation details for the GitHub issue with this key. Requirements: FR-S.1, FR-S.6. Chosen by the owner on 2026-12-27. Screens: [why-unreachable.html](../../mockups/console/why-unreachable.html) and the others beside it (approved 2026-12-27).

Today a change that couldn't reach Terraform's registry says "terraform exited with status 1". The reason is in the log, many lines up.

## Drawn

| Page | What it shows |
|---|---|
| `why-unreachable.html` | A change that can't go ahead: the console can't reach a host |
| `why-disk-full.html` | A change that didn't finish: a full disk, with a link to where it is grown |
| `why-name-taken.html` | A request whose DNS name exists already |
| `why-unknown.html` | A cause the console doesn't know: the step it stopped at |
| `why-run.html` | The same on a run's page |
| `why-service.html` | The same on a service's card |
| `why-overview.html` | The Overview and the bell |
| `why-mail.html` | An alert's mail |
| `why-sentences.html` | Every sentence, for review only |

On every page the order is the same:

1. **Why**, in one plain sentence.
2. **What was and wasn't done**, in the words each page has today. Then the one next step, with a link when the console has a page for it.
3. **The tool's own line**, small.
4. The button that is there today, with today's name.

## How the cause is found

- `Runs::Why` reads a failed run's log once, when the run ends (`RunJob`), and keeps the cause, what it names and the line's position in `runs.cause`. Pages, the bell and alerts read that. Nothing searches a log while a page loads. If it can't be worked out, the run ends all the same.
- It extends `Runs::Reach`, which already knows when Ansible can't get into an instance. Its sentences stay.
- It is asked only when the failure has no words of its own, which is an `exit_status` failure and a backup's or test's "N unreachable, N failed". A refusal the console wrote ("the plan would destroy…") is already a sentence, and stays as it is with no tool's line.
- A cause is a pattern, a sentence, and a next step. It must match in the last command that failed, not anywhere in the log: a retried timeout that then worked isn't the cause.
- What the sentence names (a host, an instance, a DNS name) comes from the match. It is used only when it has the shape of a host name or is a name the console has; otherwise the sentence does without it.
- **Who can't reach the host matters.** Terraform and Git run on the console's worker, and Ansible's tasks on the instance. So a Terraform line says "The console can't reach…", and a task's line names the instance.
- For an instance, the next step depends on its tenant. A protected or private one links to its Access tab, with "Check that payments allows it", as the rule may be there already. A public one has 80 and 443 open, so for those it says to try again in a few minutes.
- Nothing matches: the step it stopped at. For Ansible that is the service and the task's name, as the service's card finds them today. For Terraform it is the thing it was making ("Terraform couldn't make web-3"), from the error's `with …` line.

Causes in the first version, all in `why-sentences.html`: a host the console can't reach, one an instance can't reach, an instance that can't be reached, a name DNS doesn't have, a full disk, a lock, a name that is taken, a refused sign-in, and a wait that ran out.

## No secret is shown

The line comes only from `run_log_lines`, never from the tool's output directly. Four things keep a secret out:

1. **`RunLog` masked it before it was stored.** Each secret the run was given is replaced by its name. What the worker says itself is masked too before it is kept on the run, its change or its image. A tool can wrap a secret over two lines, where neither line's masking sees it: then there is no quote, and no name is taken from those lines.
2. **A task with `no_log` shows no result.** Its `censored` line is never quoted. Ansible also prints an `[ERROR]:` line for it, which `no_log` doesn't censor. It is quoted only when it is one of two messages that hold a path or the system's own error and nothing else. Otherwise the page says that the output is hidden.
3. **A second filter for what no run was given** (`Runs::LogQuote`). A link keeps only where it leads. A named value is taken out when it can be taken out whole. If anything else in the line speaks of a password, token, session, signature or the like, or looks like a known token, no line is shown.
4. **One line, 300 characters at most,** taken from about 2,000 around the cause, with control characters and colour codes removed. It is escaped as text, and never turned into a link. On any error there is no quote, and the page is shown all the same.

Mail leaves the console, so it has the sentence and never the tool's line. The bell and the Overview have only the sentence too.

## Real failures to test with

| What the tool printed | It says |
|---|---|
| `could not connect to registry.terraform.io: … Client.Timeout exceeded while awaiting headers` | The console can't reach registry.terraform.io. |
| `[ERROR]: Task failed: Module failed: Destination directory /opt/postgres does not exist`, then a `censored` result | PostgreSQL stopped at "Write password file". |
| An image pull from `production.cloudfront.docker.com` that timed out | queue-1 can't reach production.cloudfront.docker.com. |
| `The copy failed (No space left on device)` | db-1's disk is full. |
| `Permission denied (publickey)`, `Could not resolve hostname`, `timed out waiting for ping module test` | `Runs::Reach`'s sentences, as today |
| `OPNsense refused the console's key (HTTP 403)` | The same: the console wrote it, and it is a sentence already |

## Edge cases

- **Several lines in one result.** The module's own message decides. When it says nothing, the last error among the last five lines of its error output does. A line that says it tries again is never a cause, nor is anything a program printed to its normal output. When that leaves nothing sure, the page names the step.
- **A lock.** "Another change to shop is still under way" is said only when the console has a run on it. Otherwise: "Something else is using shop's Terraform state". The console never offers to break a lock.
- **A full disk** may be the console's own. The worker's disk is named as the console's, with no Grow link.
- **Access refused by a site, not by sign-in.** An HTTP 403 counts as a refused sign-in only from a host that an integration is for. From any other host the cause is not known.
- **An old run** has no cause saved. It keeps today's words. Nothing is worked out for it later.
- **A log that was cut or removed.** The cause was kept, but without its line.
- **A tool changes its words** in an update. The cause becomes "not known", which still names the step. It is never wrong, only less helpful.

## Tests

- Each row above, from the lines as printed, to the sentence, the next step and the quoted line.
- A log with a planted secret that the run was given, one it wasn't (a signed URL, `password=`), and a `no_log` task: none is in the page, the bell or the mail.
- A timeout that was retried and worked, before an error of another kind: the second is the cause.
- A host in the line that isn't shaped like one, and HTML in the line.

## Where it is

- `Runs::Why`: the sentences and next steps (`SAYS`), and what a message says besides how its tool ended (`rest`). `Runs::Why::Finder`: the patterns, for Terraform, Ansible and other tools. `Runs::LogQuote`: the second filter.
- `ChangePage#cause` and `#because`, `Run#why` and `#failed_because`, `Image#failed_because`: use these, not `failure`, for what a person reads.
- `WhyHelper`: the next step's link, the tool's line, and `run_log_path`, which opens a run's log at the line. **`why_allow_path` is the one place that says where a blocked host is allowed.** Today that is the tenant's outbound rules. With SERVICE-REACH it becomes `reach_allow_path(tenant, why.host)`, which fills the rule in.
- A change that left an instance off, gone or half moved still says that first, and why under it.

**Differs from the drawings, as built:** a wait that ran out says "PostgreSQL took too long at …", as no tool says how long for all of them. A refused sign-in says "Cloudflare refused the console's sign-in". A package manager that is busy has a sentence of its own ("db-1 is installing updates"), and so has the host's full datastore. When Ansible can't get into an instance, `Runs::Reach`'s sentences stay, with their own next step.

## Decided by the owner, 2026-12-27

1. **View log opens at the line that is quoted.**
2. **A mail has only the plain reason,** not the tool's line.
3. **The console doesn't try again by itself,** for now.
