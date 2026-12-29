# DEPLOY-KEY-INSTANCE: a deploy key belongs to one instance

Implementation details for the GitHub issue with this key. Requirements: FR-0.2, FR-2.2, FR-S.5. Decisions: [ADR 0013](../../decisions/0013-console-owned-settings-file.md), [ADR 0003](../../decisions/0003-web-and-worker-split.md). It changes [SSH-KEYS](ssh-keys.md), which has all that isn't said here.

**The drawings and this page wait for the owner's approval. Nothing is built.**

## Decided by the owner, 2026-12-28

- It is made and downloaded when the instance is requested, and it opens only that instance.
- It survives a rebuild, and moves with the instance to another tenant.
- An instance that is never deployed to can have none.
- The switch locks GitHub out of nothing.
- The laptop's and the console's key stay on every instance. His earlier picks stand where they fit: the private half is made in the browser and never stored, Replace and download, the old key goes when he presses Remove old key, and removing needs only his code.

## Drawn

| Page | What it shows |
|---|---|
| [`deploy-key-review.html`](../../mockups/console/deploy-key-review.html), [`deploy-key-review-downloaded.html`](../../mockups/console/deploy-key-review-downloaded.html) | Request instance, Review: its key, and once it is downloaded |
| [`deploy-key-review-none.html`](../../mockups/console/deploy-key-review-none.html) | A database, after Not needed |
| [`deploy-key-approve.html`](../../mockups/console/deploy-key-approve.html) | Approving the instance |
| [`deploy-key-instance.html`](../../mockups/console/deploy-key-instance.html), [`deploy-key-instance-none.html`](../../mockups/console/deploy-key-instance-none.html) | The instance's Settings, with a key and without |
| [`deploy-key-replace.html`](../../mockups/console/deploy-key-replace.html), [`deploy-key-both.html`](../../mockups/console/deploy-key-both.html) | Replacing it; old and new both work |
| [`deploy-key-remove.html`](../../mockups/console/deploy-key-remove.html) | Removing it |
| [`deploy-key-settings.html`](../../mockups/console/deploy-key-settings.html) | Settings, SSH keys: one row for each instance that has one |

## How it works

**At Request instance.** Make and download saves the public half with the request, then starts the download. Leaving Review and coming back shows the key that was made, with Replace and download, as the private half is gone. A request that is dropped or rejected takes its key with it: the next one makes another. The approval names the instance the key opens, who made it and when.

**No key.** Not needed is pressed for that one instance. A runner or a tunnel shows no deploy key at all, on Review or in Settings. One can be made later in the instance's Settings, with an approval.

**What happens to the instance:**

| | Its deploy key |
|---|---|
| Rebuilt | Goes on again by itself |
| Renamed | Goes with it. The file he downloaded keeps its old name |
| Moved to another tenant | Goes with it. No other instance gets it |
| Retired | Goes with it |
| Off, or out of reach | Goes on or comes off once it is back, as today |

**In git,** the public half is a file beside the instance's own: `instance_web-1.deploy.pub`, one line. A new or rebuilt instance's file reads it. Terraform ignores that part of an instance that exists, so an instance's file needs no change before its next rebuild. `tf-config/generated/ssh_keys/` and what `bin/tf` does for it go. That a plan stays empty is to be tried with the build.

**What goes:** Also goes on, a key kept after a move, the tenant's Settings' part, and the tenant's own Not needed.

**A tenant's key made before the switch.** Git has none today. If one is made meanwhile, each instance that has it gets it as its own and keeps it until it is replaced there. Nothing on an instance changes. Only such a key may be on more than one.

## Open

1. **An app on two instances: a key for each, or one public key allowed on both?** Pick: a key for each. It opens only its instance, as he decided. GitHub then has two secrets.
2. **Five older instances have no line for keys in their file until they are rebuilt. Where is theirs?** Pick: in the same file as everyone's, `instance_<name>.deploy.pub`. The console puts it on over SSH now, and the rebuild writes the line. The other way is to rebuild them first.
