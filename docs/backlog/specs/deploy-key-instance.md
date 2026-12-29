# DEPLOY-KEY-INSTANCE: a deploy key belongs to one instance

Implementation details for the GitHub issue with this key. Requirements: FR-0.2, FR-2.2, FR-S.5. Decisions: [ADR 0013](../../decisions/0013-console-owned-settings-file.md), [ADR 0003](../../decisions/0003-web-and-worker-split.md). It changes [SSH-KEYS](ssh-keys.md), which has all that isn't said here.

**The owner approved the drawings and this page on 2026-12-28 (#710).** It is all built.

## Decided by the owner, 2026-12-28

- It is made and downloaded when the instance is requested, and it opens only that instance, unless he pastes its public half on another too (below).
- It survives a rebuild, and moves with the instance to another tenant.
- An instance that is never deployed to can have none.
- The switch locks GitHub out of nothing.
- The laptop's and the console's key stay on every instance. His earlier picks stand where they fit: the private half is made in the browser and never stored, Replace and download, and removing needs only his code.
- **Replace swaps the key in one change.** For deploy keys only, this takes the place of his earlier pick that the old key goes when he says so. His words, on #710: "any reason to keep the old key if we went through the process to replace it with a new key? that seems to make more work and not what a traditional cloud service would do".
- **An app on two instances** can use one key for both, if he pastes its public half. He first agreed to a key for each, then said: "yeah i can just paste the public key, lets keep it simple". Make and download still makes a key for one instance. And: "yeah, one instance key doesnt need to know about the other".
- **The older instances' keys are kept as everyone's are,** in a small file beside the instance's own. None has to be rebuilt for it: the console puts the key on over SSH, and the file's line in the instance's own file comes with its next rebuild.

## Drawn

| Page | What it shows |
|---|---|
| [`deploy-key-review.html`](../../mockups/console/deploy-key-review.html), [`deploy-key-review-downloaded.html`](../../mockups/console/deploy-key-review-downloaded.html) | Request instance, Review: its key, and once it is downloaded |
| [`deploy-key-review-none.html`](../../mockups/console/deploy-key-review-none.html) | A database, after Not needed |
| [`deploy-key-approve.html`](../../mockups/console/deploy-key-approve.html) | Approving the instance |
| [`deploy-key-instance.html`](../../mockups/console/deploy-key-instance.html), [`deploy-key-instance-none.html`](../../mockups/console/deploy-key-instance-none.html) | The instance's Settings, with a key and without |
| [`deploy-key-replace.html`](../../mockups/console/deploy-key-replace.html), [`deploy-key-replace-approve.html`](../../mockups/console/deploy-key-replace-approve.html) | Replacing it, and approving that |
| [`deploy-key-replace-off.html`](../../mockups/console/deploy-key-replace-off.html) | The new key waits, as the instance is off |
| [`deploy-key-remove.html`](../../mockups/console/deploy-key-remove.html) | Removing it |
| [`deploy-key-settings.html`](../../mockups/console/deploy-key-settings.html) | Settings, SSH keys: one row for each instance that has one |

## How it works

**At Request instance.** Make and download saves the public half with the request, then starts the download. Leaving Review and coming back shows the key that was made, with Replace and download, as the private half is gone. A request that is dropped or rejected takes its key with it: the next one makes another. The approval names the instance the key opens, who made it and when.

**Paste a public key instead** is a small link wherever a key is made: on Review, in the Replace dialog, and in the one that Make and download opens in an instance's Settings, which is laid out as the Replace dialog. It may be a public key that another instance has, so one GitHub secret serves both. **No screen, approval or check compares an instance's deploy key with another instance's.** Each has its own record, file, Replace and Remove. So the approval says what this change does, "Opens web-2", and not "only". A private key is refused, and so are the console's own key and one of his that is on every instance, as those are on the instance already.

**No key.** Not needed is pressed for that one instance. A runner or a tunnel shows no deploy key at all, on Review or in Settings. One can be made later in the instance's Settings, with an approval.

**Replace.** The dialog says that the old key stops working once he approves, so the new one is saved in GitHub first. It stays open after the download, with Download again, Copy and a link to the approval. The approval shows both: the new key goes on, the old one comes off. Rejecting it leaves the old key working; if GitHub has the new one by then, it needs the old file again, or another Replace.

One run does both, in one write of the instance's file: the new key's line in, every line of the old key out. The file is never without both. The undo is the one there is today: the instance puts its old file back unless the console signs in by a new connection and finds the new key there and the old one gone. The console can't try the deploy key itself, as it never has the private half.

| When | In git | On the instance | GitHub gets in with |
|---|---|---|---|
| Before the approval, or the merge failed | Old | Old | Old |
| Merged, and the run hasn't been, failed or was undone | New | Old | Old |
| The instance is off | New | Old | Nothing, as it is off. Once it is back: old, until the run has been |
| It runs, but the console can't reach it | New | Old | Old, where GitHub can reach it |
| The run is confirmed | New | New | New |
| Rebuilt before the run | New | New | New |

- **It resumes from git's key.** The run is started again after a start from the console, by the daily run, or with Try again on the key's line. It needs no second approval, and running it twice changes nothing.
- **The old key is known by its fingerprint,** which the same change puts with the instance's removed ones in git. So an instance that comes back late loses it, also after the console's database was restored.
- **A second Replace waits for the first.** While one waits for his approval, the buttons' place has a link to that change. While the new key waits for an instance that is off, no button is shown, as drawn: that is meant. Once it is merged and the instance runs, he can replace or remove again: only the newest goes on, and every earlier one comes off.
- **What is still owed is the instance's own,** not its tenant's: which key goes on and which come off are recorded by the instance, so a rename or a move takes them along. The run that is under way, and the change, hold the instance until they end.
- **A key that was taken off and is pasted again** on the same instance goes on: its file wins, and the change takes its entry off the removed list.
- **Remove takes off every deploy key that the instance has or is owed,** the new and the old.
- **A removal counts for one instance.** The list of removed keys in git is a file of the instance's own, `instance_web-1.deploy.old`, beside its key's: a fingerprint and a date on each line. A rename or a move takes it along, and a retire deletes it. So a key that both have, pasted or a tenant's from before the switch, stays on web-2 when it is taken off web-1.
- **In that time** the key's line says that the new key waits. On an instance that is off it says no more, as no key works there. On one that runs, where the run failed or couldn't reach it, it says why, and that the old key still works. If he has saved the new one in GitHub already, deploys fail until the run is confirmed.

**What happens to the instance:**

| | Its deploy key |
|---|---|
| Rebuilt | Goes on again by itself |
| Renamed | Goes with it. The file he downloaded keeps its old name |
| Moved to another tenant | Goes with it. No other instance gets it |
| Retired | Goes with it |
| Off, or out of reach | Goes on or comes off once it is back, as today |

**In git,** the public half is a file beside the instance's own: `instance_web-1.deploy.pub`, one line. A new or rebuilt instance's file reads it, **only if it is there**: without that, removing a key would break every plan of its tenant, as Terraform stops at a file that is gone. Terraform ignores that part of an instance that exists, so an instance's file needs no change before its next rebuild. Six older instances have no such line until then. `tf-config/generated/ssh_keys/` and what `bin/tf` does for it go. A plan stays empty when the key comes, changes or goes: `modules/vm`'s `tests/deploy_key.tftest.hcl` shows it.

**An edit by hand is seen by the key's fingerprint.** The file is one line without a checksum, so the console records the fingerprint of the key that was approved. When main has another one, or a file that isn't one plain public key, no plan makes or rebuilds that instance and no run puts keys on it. Its Settings says that nobody made that key here. He keeps it with a code, or replaces it. The console remembers the approved key that it took the place of, so a Replace or a Remove takes both off. The same is asked once when the console's database was restored from before the key was made.

**Remove needs ADR 0001's exception** (a pull request that only removes a key is merged with the code given for it). The owner approved it on 2026-12-28. The key leaves git first, then the instance, as with Replace. The code counts for that key, that change and that person, for a day; a rejected or failed change needs a new one. A key that was its tenant's and has no file of its own yet waits for an approval instead, as no key leaves git.

**Ours, not the owner's:** that a rename carries the key, that a runner or a tunnel shows none, that a removal counts for one instance and is listed in a file of its own (so two instances' changes never write the same file, where the drawn-up page had one list with the instance's name), that Remove takes off both the new and the old key, that the key's file is read only if it is there, and what is said here of a second Replace and of an edit by hand.

**What goes:** Also goes on, a key kept after a move, the tenant's Settings' part, and the tenant's own Not needed.

**A tenant's key made before the switch.** Git has none today. If one is made meanwhile, each instance that has it gets it as its own and keeps it until it is replaced there. Nothing on an instance changes.

## Order of the work

1. **The key's file, and the line that reads it,** with the proof that they plan nothing for an instance that exists. **Built.**
2. **The switch.** Request instance, the approval, a rebuild, a rename, a move and a retire, the run that puts keys on, the instance's Settings and Settings, SSH keys. No tenant key any more. The file goes into first boot's data as it is, so a plan that makes or rebuilds an instance is refused unless its file is one plain public key: one line, no options, no link. The worker and `bin/tf` both check it. **Built.** What stays for changes from before it, `tf-config/generated/ssh_keys/` and the database's tenant keys, goes once none of those waits.
3. **Replace.** **Built.**
4. **Remove,** with ADR 0001's exception, approved on 2026-12-28. **Built.**
