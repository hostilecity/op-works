# SSH-KEYS: who can sign in to the instances

Implementation details for the GitHub issue with this key. Requirements: FR-0.2, FR-2.2, FR-7.2, FR-S.5. Decisions: [ADR 0012](../../decisions/0012-terraform-values-in-git.md), [ADR 0013](../../decisions/0013-console-owned-settings-file.md), [ADR 0003](../../decisions/0003-web-and-worker-split.md), [ADR 0026](../../decisions/0026-tenant-rails.md). Approved by the owner on 2026-12-28, with the three picks below. Built in steps: 1, 2 and the laptop's part of 3 are built. **Since then the owner decided that a deploy key belongs to one instance:** [below](#a-deploy-key-belongs-to-one-instance).

## Decided by the owner, 2026-12-28

- Three kinds of key: his laptop's, the console's, and **one deploy key per app**, on that app's tenant only. Later that day: it belongs to one instance.
- **A new instance comes with all three.** The deploy key's pair can be downloaded right then, and is never stored.
- **A rebuild puts all three back** by itself.
- **SSH keys is a page in Settings,** where the laptop's and the console's key can be rotated.

He approved the drawings with these answers:

1. **A tenant's first deploy key is downloaded before Request,** or Not needed is pressed.
2. **The old laptop or deploy key goes when he says that the new one works.** Later that day, for a deploy key: it goes in the same change ([DEPLOY-KEY-INSTANCE](deploy-key-instance.md)).
3. **Removing a key needs his code in the dialog, and no approval page.** It is still a pull request.

## Drawn

| Page | What it shows |
|---|---|
| [`keys-settings.html`](../../mockups/console/keys-settings.html) | Settings, SSH keys |
| [`keys-rotate.html`](../../mockups/console/keys-rotate.html), [`keys-refused.html`](../../mockups/console/keys-refused.html) | Rotating the laptop's key; a private key pasted by mistake |
| [`keys-both.html`](../../mockups/console/keys-both.html) | Its new key is on, and the old one waits to be removed. Not built: he chose to swap at once |
| [`keys-rotate-approve.html`](../../mockups/console/keys-rotate-approve.html) | Approving a rotation of the console's key |
| [`keys-rotating.html`](../../mockups/console/keys-rotating.html), [`keys-give-up.html`](../../mockups/console/keys-give-up.html) | One instance left; finishing without it |
| [`keys-review.html`](../../mockups/console/keys-review.html), [`keys-review-downloaded.html`](../../mockups/console/keys-review-downloaded.html) | Request instance, Review: the tenant's first deploy key |
| [`keys-review-unused.html`](../../mockups/console/keys-review-unused.html), [`keys-approve-unused.html`](../../mockups/console/keys-approve-unused.html) | A deploy key that was made earlier and never used; approving an instance with it |
| [`keys-review-has.html`](../../mockups/console/keys-review-has.html) | The same in a tenant that has one |
| [`keys-approve.html`](../../mockups/console/keys-approve.html) | Approving that instance with its new key |
| [`keys-tenant.html`](../../mockups/console/keys-tenant.html), [`keys-tenant-replace.html`](../../mockups/console/keys-tenant-replace.html) | A tenant's deploy key, and replacing it |

## A deploy key belongs to one instance

The owner decided this on 2026-12-28, after steps 1, 2a and 2b were built for a tenant's key. Where this page speaks of a tenant's deploy key, it says what was live before that. [DEPLOY-KEY-INSTANCE](deploy-key-instance.md) has taken its place: it is built. He approved its drawings that day (#710). His laptop's and the console's key are as below.

## Which key goes where

| Key | Goes on | Kept where |
|---|---|---|
| The laptop's, and any other personal one | Every instance | Settings, SSH keys |
| The console's | Every instance. It can be rotated, never removed | The same page |
| A tenant's deploy key | Every instance of the tenant, on all its rails | The tenant's Settings. The page in Settings lists it, with a link |

All of them sign in as the admin user (`engineer` today). It has sudo without a password, so **a deploy key is as good as root.** A user of its own wouldn't change that, since who can use Docker is root too. It is said once, where the key is made or added.

**A tenant has one deploy key.** Several apps in one tenant share it, so each can sign in to the others' instances. That is the reason to give apps tenants of their own.

A key opens no network. The runner still needs a way to port 22 (ADR 0026).

## The deploy key at Request instance

**It is made in the browser,** with WebCrypto (Ed25519), and written as an OpenSSH private key. Only the public half is sent. The server never has the private one, so "never stored" needs no promise. MADE-PASSWORD's password is made on the server because the database has to be given it. Nothing here needs the private half.

- **On Review, before sending.** After Request the page is gone, and the key with it. Make and download saves the public half first, then starts the download.
- **The browser sends the fingerprint it worked out too.** The server works it out from the public half and refuses another, so a key that was written wrong is found before he has the file.
- **The private half is only in the page's memory:** not in the page's text, an address, the browser's storage or Turbo's cache. While the page is open it can be downloaded again, or copied.
- **Not needed** is for a tenant that gets no deploys. The instance then has two keys, and the tenant's next request doesn't ask again. One can be made later in the tenant's Settings.
- **In a tenant that has a key in use, there is nothing to download.** Its key goes on.
- **It goes on the tenant's other instances too,** and the approval lists them.
- **The file** is `shop-deploy-key`, after the tenant. Its text goes in GitHub as `SSH_PRIVATE_KEY`, in the app's production environment. Copy keeps the last line break: OpenSSH may refuse a key without it.
- **On a phone** the file lands in Files or Downloads, and some browsers ask first. Copy is there for that: it is what GitHub's secret needs anyway. A copy may be shared with one's other devices by the phone.
- **A browser that can't make one** gets the field for a public key, with the `ssh-keygen` line. Never a key made on the server. Chrome can since 137, Safari since 17 and Firefox since 129. Phones are to be tried, the console installed as an app too.

**A key that was never used isn't trusted for being there.** Saving the public half asks for no code, so someone with a stolen session could leave one of theirs for a later request. Until the key has been on an instance:

- Review shows who made it and when, and that it was never used. **Replace and download** (the owner asked for words that say it is replaced and downloaded again, 2026-12-28) makes another in its place, and a line says that the earlier file stops working.
- Every approval that carries it shows it as new, with the same words and the fingerprint. The approval asks for the code.

**A key he has for a change that never happened:**

| What happened | What he sees |
|---|---|
| The page is left or loaded again before sending | Review shows the key, never used, with Replace and download |
| Sent twice | The same public half, so one key |
| Two first requests in one tenant, both on Review | The first key that is saved is the tenant's. The second Make and download is refused before it downloads anything, and shows that key |
| Another request for the tenant while the first waits | The same key goes on it. Each change carries it, so either can be rejected |
| He wants another key while a request waits with this one | There is no button: the change that has it is named and linked. Finish or reject it first |
| Rejected or failed | The public half stays with the tenant. The next request uses it, and his file works then |
| The file is lost | Replace and download: on Review while it was never used, in the tenant's Settings after |

## A rebuild

It asks nothing. The plan takes the lists as they are then: every personal key, the console's, the tenant's deploy key. One added by hand isn't put back, and the rebuild's dialog says so where there is one.

## Pasting a key

- **A private key is refused in the browser,** before anything is sent, and the field is emptied. The server refuses it too, for a page without script. The parameter is filtered from the log, and the refused text isn't drawn again.
- **Types:** as for the console's own key today (`VmAccess.refusal`): Ed25519, ECDSA, or RSA of 3072 bits or more.
- **One line, no options** (`command=`, `from=`). Its comment is replaced by the name.
- **A key that is there already is refused,** with where it is. The same deploy key in two tenants is that too.

## In git

Public keys only, in files the console generates:

- `tf-config/generated/ssh_keys.tfvars` sets `admin_ssh_public_keys`: the personal keys and the console's. The line left `shared.tfvars` with the same keys, so nothing changed.
- `tf-config/generated/ssh_keys/<tenant>.tfvars` has the tenant's `deploy_ssh_public_keys`. No root declares it: the worker (`Runs::ConsoleKey`) and `bin/tf` read the file and add the key to `admin_ssh_public_keys` for that tenant's root. So no root and no instance file that exists had to change for it.
- `tf-config/generated/ssh_keys_removed.yml` has the fingerprint of each key that was taken off every instance, with its name and when. An instance that was off then loses it from this.

`tf-config/bin/tf` passes the first after `shared.tfvars`, so a plan from the laptop has the same keys.

**Main is the list, never the console's database.** A database that was restored may be older. A key on main that nobody approved in this console stops the run before it touches an instance. The page shows it, to be approved or taken off. So does `admin_ssh_public_keys` in a root's `terraform.auto.tfvars`, which would win over the generated file.

**A plan that is older than a change of keys is made again.** `Runs::MainMoved::READS` gets the first file and the change's tenant's own.

**Needs an amendment of ADR 0013,** which names each file the console may write, and of ADR 0003 for the new run. Who added a key and when is in the console and the audit log, and in git's history.

**Terraform never puts a key on an instance that exists.** User data is ignored after the first boot (`modules/vm`), so a change of keys restarts nothing.

## On the instances that exist

A new playbook run, not a service, changes the admin user's `authorized_keys`.

**It goes by the key itself,** not by its name or a mark:

- A key on the list gets one plain line. Any other line with it goes, also one with options.
- A removed key loses every line with it, also one that was added by hand, and also in `authorized_keys2`, which OpenSSH reads too.
- **A key that is on neither list is never touched.** Those are the ones added by hand: in a closed line at the foot of the page, by instance, with name and fingerprint. Both files are read for it.

A file of its own for our keys was the other way. It needs a change of sshd's settings on every instance, and a mistake there locks everybody out.

**It undoes itself:**

1. Where the console has no sudo, nothing is changed, and the instance is named.
2. The old files are kept, and an undo is set: after 2 minutes, and at the next start of the instance if that comes first.
3. The new file is written whole, then renamed.
4. The console signs in with **a fresh connection and only the key that is tested**: `ControlPath=none`, `IdentitiesOnly=yes`, no agent. Ansible keeps a connection open for 60 seconds, and one that is open proves nothing.
5. Over that connection it stops the undo, checks that it is stopped and hasn't run, and reads the file again. Only when the file is as written is it recorded as done.

If any of it fails, the instance has its old keys back and is named. If someone edited the file meanwhile, only what the console added is taken out, and theirs stays.

- **The console's key is always on the list.** The last personal key can't be removed, only rotated: without it nobody gets in when the console is down.
- **One instance at a time.** One that fails doesn't stop the others. The change says which are left.
- **An instance that is off or can't be reached** gets it when the console next signs in there: after a start from the console, or at the daily check. No second approval. Until then the page names it. **For a removed key that matters:** it still works on one that runs and can't be reached, and on one that is off once it is back, until the run has been.
- **Drift:** the daily check reads the files. A key of ours that is missing, or a removed one that is back, is shown on the page with Put it back. It isn't changed by itself.

**The instance's page** gets one line in its closed Details: "SSH keys: 3, and 1 added by hand", with a link.

## Rotating and replacing

The laptop's and the console's key have **Rotate**. A deploy key has **Replace and download**, since there is a new file to take. A deploy key is swapped in one change ([DEPLOY-KEY-INSTANCE](deploy-key-instance.md)). So is the laptop's: **swapped at once** (the owner, 2026-12-29). For the console's: **the new one goes on, both work, the old one goes.** One change, one approval for all instances. It resumes where it stopped: what each instance has is recorded as it is confirmed.

**The second half is a second pull request.** For the console's key, the console opens and merges it within that approval, and the approval page names it. It says "take this fingerprint off", and is made from main's list as it is then.

**A key has one rotation at a time, and it blocks no other key.** An instance can be off for weeks. Meanwhile keys are added, removed and rotated as ever.

**The laptop's.** He pastes the new public key. One change with one approval puts it in the old one's place on main, and the old one's fingerprint with those that were taken off. Each instance swaps them in one write, with the same undo. One that is off, or can't be reached, is named, and swaps when it is back. The console can't try his private key, so the dialog says to make sure that it works: with a wrong one he can't sign in to any instance that is on. Then he rotates it again, or adds another key, in the console. Both work also while the first swap isn't done everywhere. (The owner on 2026-12-29: "Swap at once". Until then the old key was to stay until he removed it, as `keys-both.html` draws it.)

**A deploy key** is one instance's, and Replace and download swaps it: [DEPLOY-KEY-INSTANCE](deploy-key-instance.md).

**The console's own.** Nothing is pasted.

1. Rotate: the worker makes the pair and seals the private half beside today's, in the Instance access integration. Neither the web app nor git has it. The approval shows its fingerprint. Rejecting deletes it.
2. Approved: signed in with the old key, the worker puts the new one on each instance, then signs in there with only the new one.
3. An instance made or rebuilt meanwhile gets both, and is on the list too.
4. The new key works on all: it becomes the integration's key.
5. **The console's database is backed up,** with the new key in it. The worker starts that backup and waits until it is checked.
6. Signed in with only the new key, the worker takes the old one off each instance, then deletes the old private half.

**Why the backup comes before the old key goes:** a database restored from before step 4 has only the old key, and the console would be locked out of everything. Without a backup set up for the console's own database, Rotate says so in the button's place. If the backup fails, both keys stay and the page says why.

**One instance is left:** both keys are kept, also on those that are done, and the page names it. The worker does its other work with the old key until the switch and with the new one after it, since each is on every instance then. Only a sign-in with the new key alone confirms an instance. When the instance is back, it finishes by itself.

**Finishing without it:** the old key goes from the others, after the backup, and is deleted. The console can't sign in there any more: no checks, installs or updates. It shows the line to add by hand, or the instance is rebuilt. His own key still works there.

**An instance that is put back to a snapshot from before the switch** has only the old key, and refuses the console. The page shows the same line to add there by hand. Once Read again gets in, the rotation goes on.

**Replacing the key in Integrations** stays for the case where the console has lost it. It is refused while a rotation is under way, with a link to it. Until step 4 the rotation can be stopped there: the new key is taken off where it was put, and deleted. After it, it can only be finished.

**What else trusts the console's key:**

| What | In a rotation |
|---|---|
| The console's own instance | Like the others, and last. Docker and PostgreSQL aren't touched |
| Instances of legacy tenants, or made by hand | Like the others. One the console can't sign in to is waited for, or he finishes without it: it may have been off since before the console kept when it signed in |
| `shared.tfvars` | Its line moves to the generated file, so no old key stays behind there |
| Image test boots | They are given the generated file in place of `shared.tfvars`' line. Nobody signs in to one, and it is destroyed |
| Changes that wait for approval and make an instance | Planned again, and approved again, as when the key is replaced today |
| Deploy's own key for the console (`SSH_PRIVATE_KEY`) | Another key, added by hand. It stays, and is listed as such |

**The recovery runbook** (console-recovery) gets two changes. It reads the keys from the generated files. And after a restore from a backup that is older than the last rotation, one step: with the laptop's key, put the public half of the key that the restored console has on each instance, and on main's list. The console's page shows the line.

## Taking a key off

- **The instances don't wait for git.** Once his code is given, no new or rebuilt instance gets it. The worker looks at main's list first. Then the runs that take it off every instance that answers start, and the pull request is opened. It takes the key off the list and puts its fingerprint with the removed ones, from which the rest lose it.
- **The code is for that key and those instances.** If either is another by the time it is sent, it asks again.
- **Never the last personal one, nor the console's.** Where none of the others is known to be on an instance, the dialog names it.
- **A removal that is rejected or fails** leaves the key on main. If it was being taken off by then, no instance gets it again until **Put it back**, which asks for a code.
- **Sessions that are open stay open** until they end, and the dialog says so.
- A key that was removed can be added again. It then leaves the removed ones.

## Tests

- The private half is in no request: a browser test reads all that was sent. `ssh-keygen -y` on the downloaded file gives the public half.
- A pasted private key reaches no log, table, page or audit entry, with and without script.
- A public half whose fingerprint isn't the one the browser sent is refused. Copy ends with a line break.
- The run, on files with our keys, removed ones and others, with options and in `authorized_keys2`: no other key is lost, also when it stops at any point. It runs twice without a change.
- The sign-in test fails when only the other key works, and when an older connection is still open.
- The undo: it runs at a restart, and one that ran just before it was stopped is never recorded as done.
- A key on main that wasn't approved stops the run, in the generated files and in a root's `terraform.auto.tfvars`.
- While a rotation waits, another key is added and removed, and the rotation's second pull request keeps that.
- The old private key is there until a backup made after the switch is checked.
- No list without the console's key or without a personal key can be written, from a posted form either.
- A rotation that is stopped after each step goes on from there, and at no point is the only key the console has missing from an instance.
- A new and a rebuilt instance has all three, and a removed key from the approval on is on neither.

**On the homelab,** as nothing here was tried:

1. The undo puts the old file back when the console can't sign in, and when the instance is restarted within the 2 minutes.
2. A removed key doesn't come back after a reboot. The first boot's user data still has it, and cloud-init must not run that part again.
3. The console's key is rotated with one instance off, which is then started.
4. Download and Copy on an iPhone and an Android phone, in the browser and in the installed app.
5. A console restored from a backup older than the rotation gets back in with the runbook's step.

## Order of the work

1. **New and rebuilt instances.** The tenant's deploy key, made on Review or in the tenant's Settings, in git, on the approval, and on each instance that is made or rebuilt from then on. The personal keys stay in `shared.tfvars`, and Review shows them as the worker last read them. In the tenant's Settings a key can be made, pasted, and replaced while it was never used. One that is in use says which instances have it. **Built.**
2. **Instances that exist,** in two parts:
   - **2a, on.** The run, which only adds. A deploy key goes on the tenant's instances with the approval of a new instance (**Also goes on**), with a change of its own (kind `deploy_key`, when main hasn't got the key), or from the tenant's Settings with a code (when main has it and it was approved before). Settings says where it is, where it isn't and why, with Try again. An instance that is off gets it after a start from the console, or at the daily run. **Built.**
   - **2b, seen.** Settings, SSH keys: where each key is, as a daily run reads it on each instance (`ssh_keys_read`), keys added by hand, and a deploy key that an instance kept when it moved to another tenant. It changes nothing on them. **Built.**
   - **2c, off.** Remove: for a deploy key ([DEPLOY-KEY-INSTANCE](deploy-key-instance.md)), and for a personal key. Every root that has instances is planned for the second, and the code stands for the approval only when none of those plans does anything. **Built.**
   - **2e, Add for a key on every instance,** and those keys' own file. The list left `shared.tfvars` in a pull request of its own, once that release was live: only then does Add show. A key on main that nobody added here stops the run and is asked about, but for the console's own earlier key, which only has to go from main. **Built.**
3. **Rotating** the laptop's key and the console's. **Built.** Replace and download for a deploy key in use is built in [DEPLOY-KEY-INSTANCE](deploy-key-instance.md).

A key that main has and nobody made in this console is said to be that on Review and on the approval. From step 2 it also stops a run.
