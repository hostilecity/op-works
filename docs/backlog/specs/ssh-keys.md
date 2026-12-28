# SSH-KEYS: who can sign in to the instances

Implementation details for the GitHub issue with this key. Requirements: FR-0.2, FR-2.2, FR-7.2, FR-S.5. Decisions: [ADR 0012](../../decisions/0012-terraform-values-in-git.md), [ADR 0013](../../decisions/0013-console-owned-settings-file.md), [ADR 0003](../../decisions/0003-web-and-worker-split.md), [ADR 0026](../../decisions/0026-tenant-rails.md). The mockups are for the owner's approval; nothing is built.

## Decided by the owner, 2026-12-28

- Three kinds of key: his laptop's, the console's, and **one deploy key per app**.
- **A new instance comes with all three.** The deploy key's pair can be downloaded right then, and is never stored.
- **A rebuild puts all three back** by itself.
- **SSH keys is a page in Settings,** where the laptop's and the console's key can be rotated.

The rest is a proposal.

## Drawn

| Page | What it shows |
|---|---|
| [`keys-settings.html`](../../mockups/console/keys-settings.html) | Settings, SSH keys |
| [`keys-rotate.html`](../../mockups/console/keys-rotate.html), [`keys-refused.html`](../../mockups/console/keys-refused.html) | Rotating the laptop's key; a private key pasted by mistake |
| [`keys-both.html`](../../mockups/console/keys-both.html) | Its new key is on, and the old one waits to be removed |
| [`keys-rotate-approve.html`](../../mockups/console/keys-rotate-approve.html) | Approving a rotation of the console's key |
| [`keys-rotating.html`](../../mockups/console/keys-rotating.html), [`keys-give-up.html`](../../mockups/console/keys-give-up.html) | One instance left; finishing without it |
| [`keys-review.html`](../../mockups/console/keys-review.html), [`keys-review-downloaded.html`](../../mockups/console/keys-review-downloaded.html) | Request instance, Review: the tenant's first deploy key |
| [`keys-review-has.html`](../../mockups/console/keys-review-has.html) | The same in a tenant that has one |
| [`keys-approve.html`](../../mockups/console/keys-approve.html) | Approving that instance with its new key |
| [`keys-tenant.html`](../../mockups/console/keys-tenant.html), [`keys-tenant-rotate.html`](../../mockups/console/keys-tenant-rotate.html) | A tenant's deploy keys, and rotating one |

## Which key goes where

| Key | Goes on | Kept where |
|---|---|---|
| The laptop's, and any other personal one | Every instance | Settings, SSH keys |
| The console's | Every instance. It can be rotated, never removed | The same page |
| A deploy key | Every instance of its tenant, on all its rails | The tenant's Settings. The page in Settings lists it, with a link |

All of them sign in as the admin user (`engineer` today). It has sudo without a password, so **a deploy key is as good as root.** A user of its own wouldn't change that, since who can use Docker is root too. It is said once, where the key is made or added.

A key opens no network. The runner still needs a way to port 22 (ADR 0026).

## The deploy key at Request instance

**It is made in the browser,** with WebCrypto (Ed25519), and written as an OpenSSH private key. Only the public half is sent. The server never has the private one, so "never stored" needs no promise. MADE-PASSWORD's password is made on the server because the database has to be given it. Nothing here needs the private half.

- **On Review, before sending.** After Request the page is gone, and the key with it. Make and download saves the public half in the request's draft first, then starts the download.
- **The private half is only in the page's memory:** not in the page's text, an address, the browser's storage or Turbo's cache. While the page is open it can be downloaded again, or copied.
- **No code is asked for it.** The server reveals nothing. The approval asks for one, and shows the key's fingerprint.
- **In a tenant that has a key, there is nothing to download.** Its key goes on.
- **It goes on the tenant's other instances too,** and the approval lists them.
- **The file** is `shop-deploy-key`, after the tenant. Its text goes in GitHub as `SSH_PRIVATE_KEY`, in the app's production environment.
- **On a phone** the file lands in Files or Downloads, and some browsers ask first. Copy is there for that: it is what GitHub's secret needs anyway. A copy may be shared with one's other devices by the phone.
- **A browser that can't make one** gets the field for a public key, with the `ssh-keygen` line. Never a key made on the server. Chrome can since 137, Safari since 17 and Firefox since 129. Phones are to be tried.

**A key he has for a change that never happened:**

| What happened | What he sees |
|---|---|
| The page is left or loaded again before sending | Review says that a key was downloaded, with its fingerprint, and Make a new one |
| Sent twice | The same public half, so one key |
| Another request for the tenant while the first waits | The same key goes on it. Each change carries it, so either can be rejected |
| Rejected or failed | The public half stays with the tenant, "Not on an instance yet". The next request uses it, and his file works then |
| The file is lost | Rotate in the tenant's Settings, or Make a new one before it is on an instance |

## A rebuild

It asks nothing. The plan takes the lists as they are then: every personal key, the console's, the tenant's deploy keys. One added by hand isn't put back, and the rebuild's dialog says so where there is one.

## Pasting a key

- **A private key is refused in the browser,** before anything is sent, and the field is emptied. The server refuses it too, for a page without script. The parameter is filtered from the log, and the refused text isn't drawn again.
- **Types:** as for the console's own key today (`VmAccess.refusal`): Ed25519, ECDSA, or RSA of 3072 bits or more.
- **One line, no options** (`command=`, `from=`). Its comment is replaced by the name.
- **A key that is there already is refused,** with where it is. The same deploy key in two tenants is that too.

## In git

Public keys only, in files the console generates:

- `tf-config/generated/ssh_keys.tfvars` sets `admin_ssh_public_keys`: the personal keys and the console's. The line leaves `shared.tfvars` in the pull request that builds this, with the same keys, so nothing changes. `tf-config/bin/tf` passes the file after `shared.tfvars`.
- `tf-config/generated/ssh_keys/<tenant>.tfvars` has a tenant's deploy keys. The worker adds them for that tenant's plans, as it adds its own today (`Runs::ConsoleKey`). A plan from the laptop doesn't have them.

**Needs an amendment of ADR 0013,** which names each file the console may write, and of ADR 0003 for the new run. Who added a key and when is in the console and the audit log, and in git's history.

**Terraform never puts a key on an instance that exists.** User data is ignored after the first boot (`modules/vm`), so a change of keys restarts nothing.

## On the instances that exist

A new playbook run, not a service, changes `~engineer/.ssh/authorized_keys`:

- **Each line the console puts has its mark** in the comment, on first boot too. The run adds what is missing and takes off marked lines that aren't on the list. **A line without the mark is never touched.** Today's two keys have no mark: the run knows them by their key and marks them.
- **A file of its own was the other way.** It needs a change of sshd's settings on every instance, and a mistake there locks everybody out.
- **The file is written whole, then renamed.** Before it, a timer is set on the instance that puts the old file back after 2 minutes. The console signs in anew and stops the timer. If it can't, the instance heals itself and the run has failed.
- **The console's key is always on the list.** The last personal key can't be removed, only rotated: without it nobody gets in when the console is down.
- **One instance at a time, the console's own last.** One that fails doesn't stop the others. The change says which are left.
- **An instance that is off or can't be reached** gets it when the console next signs in there: after a start from the console, or at the daily check. No second approval. Until then the page names it. **For a removed key that matters:** it still works there.
- **Drift:** the daily check reads the file. A key of ours that is missing, or a removed one that is back, is shown on the page with Put it back. It isn't changed by itself.

**Keys added by hand** are listed in a closed line at the foot of the page, by instance, with name and fingerprint.

**The instance's page** gets one line in its closed Details: "SSH keys: 3, and 1 added by hand", with a link.

## Rotating

The same for every key: **the new one goes on, both work, the old one goes.** One change, one approval for all instances. The second half is a second pull request, which the console opens and merges within that approval, and which the approval page names. It resumes where it stopped: what each instance has is recorded as it is confirmed. A key has one rotation at a time.

**The laptop's.** He pastes the new public key. The console can't try his private one, so the old key stays until he presses Remove old key. If the laptop was lost or stolen, he presses it as soon as the new one is on. The Overview shows it as waiting for him.

**A deploy key.** The same, made or pasted. He saves the new one in GitHub in between, so no deploy fails.

**The console's own.** Nothing is pasted.

1. Rotate: the worker makes the pair and seals the private half beside today's, in the Instance access integration. Neither the web app nor git has it. The approval shows its fingerprint. Rejecting deletes it.
2. Approved: signed in with the old key, the worker puts the new one on each instance, then signs in there with the new one.
3. An instance made or rebuilt meanwhile gets both, and is on the list too.
4. Signed in with the new key on all: it becomes the integration's key. Signed in with it, the worker takes the old one off each instance, then deletes the old private half.

**One instance is left:** both keys are kept, also on those that are done, and the page names it. The worker tries the new key first and then the old, so everything else goes on. When the instance is back, it finishes by itself.

**Finishing without it:** the old key goes from the others and is deleted. The console can't sign in there any more: no checks, installs or updates. It shows the line to add by hand, or the instance is rebuilt. His own key still works there.

**What else trusts the console's key:**

| What | In a rotation |
|---|---|
| The console's own instance | Like the others, and last. Docker and PostgreSQL aren't touched |
| Instances of legacy tenants, or made by hand | Like the others, if the console can sign in. One it never could is named and not waited for |
| `shared.tfvars` | Its line moves to the generated file, so no old key stays behind there |
| Image builds and test boots | Nothing: they don't use it |
| Changes that wait for approval and make an instance | Planned again, and approved again, as when the key is replaced today |
| Deploy's own key for the console (`SSH_PRIVATE_KEY`) | Another key, added by hand. It stays, and is listed as such |
| Runbooks | console-setup's "Replacing the key" becomes this page. console-recovery reads the keys from the generated file |

Replacing the key in Integrations stays for the case where the console has lost it.

## Taking a key off

Everywhere it is, and never the last personal one. **Sessions that are open stay open** until they end, and the dialog says so. A rebuild from an older plan can't bring it back: the plan is made again when the lists have changed.

## Tests

- The private half is in no request: a browser test reads all that was sent. `ssh-keygen -y` on the downloaded file gives the public half.
- A pasted private key reaches no log, table, page or audit entry, with and without script.
- The run, on a file with marked, unmarked and first-boot lines: nothing unmarked is lost, also when it stops at any point. It runs twice without a change.
- No list without the console's key or without a personal key can be written, from a posted form either.
- A rotation that is stopped after each step goes on from there, and at no point is the only key the console has missing from an instance.
- A new and a rebuilt instance has all three.

**On the homelab,** as nothing here was tried:

1. The timer puts the old file back when the console can't sign in.
2. A removed key doesn't come back after a reboot. The first boot's user data still has it, and cloud-init must not run that part again.
3. The console's key is rotated with one instance off, which is then started.
4. Download and Copy on an iPhone and an Android phone.

## Order of the work

1. The files, the run, the page with Add and Remove, and the three keys on new and rebuilt instances.
2. The deploy key made at Request instance and in the tenant's Settings.
3. Rotating the laptop's and deploy keys, then the console's.

## Open, for the owner

1. **Must a tenant's first deploy key be downloaded before Request?** Pick: yes. He said that an instance comes with all three, and without it the third would be missing with nobody told.
2. **When does the old laptop or deploy key go: at once, or when he says that the new one works?** Pick: when he says. The console can't try his key, and a wrong paste would lock him out.
3. **Does removing a key need the approval page too?** Pick: no. The dialog asks for his code, and that is the approval: a stolen key can't wait. It is still a pull request.
