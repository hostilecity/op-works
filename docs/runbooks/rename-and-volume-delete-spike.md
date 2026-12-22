# Rename and volume-delete spike

One session on one throwaway VM. It answers what must be known before two things are built:

- **Renaming an instance** ([INSTANCE-RENAME](../backlog/specs/instance-rename.md), #401)
- **Deleting an attached volume** ([VOLUME-DELETE-ATTACHED](../backlog/specs/volume-delete-attached.md), #386)

About 45 minutes, much of it waiting. Each step is one command.

**It can't touch a real instance.** The kit, `tf-config/test-rename/`, has its own state on your Mac and fixed names: `spike-old`, `spike-new` and the folder `volumes/spike-rename`. Each command plans first. It applies by itself only when the plan is exactly what the step expects, and stops otherwise.

## Before you start

On your Mac, on the VPN:

- Terraform 1.17, and `jq`.
- Your usual clone of op-works, on `main`, up to date. Its `tf-config/terraform.tfvars` holds the vSphere login.
- The SSH key named in `tf-config/shared.tfvars`, loaded: `ssh-add -l` lists it.
- A copy of the current Debian image's `.ova`.

## Setup

1. Go to the kit:

   ```
   cd tf-config/test-rename
   ```

2. Set it up, with your image's path and your DNS zone:

   ```
   ./spike.sh setup /path/to/image.ova example.net
   ```

   The zone turns the DNS part on. It needs `cloudflare_api_token` in `terraform.tfvars`. Without that token, leave the zone out.

   **Expect:** `Ready.`

## The steps

After each one, expect `PASS` lines, then `is done`.

If you see **`FAIL`**, carry on: that is an answer too.

If you see **`STOP`**, go to [If it stops](#if-it-stops).

### 1. Create the VM (5 minutes)

```
./spike.sh create
```

### 2. Rename it (3 minutes)

```
./spike.sh rename
```

**Expect:** only the name changes, no restart, the volume still mounted. With DNS on: the new name works and the old one is gone.

### 3. OPNsense (3 minutes, optional)

Skip it if `terraform.tfvars` has no `opnsense_url`, `opnsense_api_key` and `opnsense_api_secret`.

```
./spike.sh firewall
```

It makes two aliases and one rule, renames them, and leaves the rule switched off.

With DNS on, also look at OPNsense:

1. Open **Firewall › Diagnostics › Aliases**.
2. Choose `spike_new_host`.
3. Refresh until it lists the VM's address.
4. Write down the time. You'll paste it at the end.

If it's still empty after 10 minutes, write down "empty after 10 minutes" and go on.

### 4. Change the hostname (8 minutes)

```
./spike.sh hostname
```

It restarts the VM twice by itself.

**Expect:** after each restart, the hostname is still `spike-new`.

### 5. Rebuild it (5 minutes)

```
./spike.sh rebuild
```

**Expect:** the VM is replaced, and the volume comes back with its data.

### 6. Look at the delete plans (2 minutes)

```
./spike.sh plans
```

Nothing is applied. If it says to run `by-hand`, go to [step 10](#10-only-if-step-6-said-so-by-hand).

### 7. Delete both at once (3 minutes)

```
./spike.sh together
```

**Expect:** the delete fails because the file is locked, and nothing has changed. That failure is the expected answer, so it isn't a `STOP`.

### 8. Delete in two applies (4 minutes)

```
./spike.sh two
```

**Expect:** the disk comes off first, then the file goes.

### 9. Delete in one apply, the other order (4 minutes)

```
./spike.sh cbd
```

**Expect:** the VM changes first, then the file goes. Now go to [Clean up](#clean-up).

### 10. Only if step 6 said so: by hand

```
./spike.sh by-hand
```

It tells you what to click in ESXi's host client, and waits.

## Clean up

1. Remove everything:

   ```
   ./spike.sh clean
   ```

   **Expect:** `everything the spike made is gone`.

2. In ESXi's host client, open **Storage › datastore1 › Datastore browser › volumes**. If an empty `spike-rename` folder is there, delete that folder.

## Ubuntu (10 minutes, optional)

Only if you have an Ubuntu 26.04 `.ova`. Clean up first.

```
./spike.sh ubuntu /path/to/ubuntu.ova
```

It makes a VM, changes its hostname, restarts it twice and removes it.

## Paste back

```
./spike.sh answers
```

Paste all of it, with the time you wrote down in step 3. It holds no password, key, plan or state. **Never paste anything else from `out/`.**

## If it stops

`STOP` means the step found something unexpected. Any plan that wasn't as expected was not applied.

1. Copy the answers now: `./spike.sh answers`.
2. Run `./spike.sh clean`.
3. Paste the answers. Nothing needs to be run again until you hear back.

**If `clean` stops too,** remove the VM by hand:

1. In the host client, find `spike-old` or `spike-new`. Power it off.
2. **Actions › Delete.**
3. In the datastore browser, delete the folder `volumes/spike-rename`. Nothing else.
4. With DNS on: in Cloudflare, delete the records `spike-old-vm` and `spike-new-vm`, if they are there.
5. With OPNsense: under **Firewall › Automation › Filter**, delete the rule that starts with "spike rule". Then under **Firewall › Aliases**, delete the four that can exist: `spike_old_host`, `spike_old_https`, `spike_new_host`, `spike_new_https`.
6. On your Mac, in the kit's folder: `rm -rf out`.

**If the VM doesn't answer over SSH,** check that the VPN is on, and that `ssh-add -l` lists the key. Then run the same step again if it was `create`, `hostname` or `rebuild`. For any other, clean up and start again.

**If step 7 deletes the file after all,** it says `FAIL` and goes on. The next step makes a new volume. Nothing on it was worth keeping.

## What stays unproven if you skip a part

| Skipped | Not known until the first real rename |
|---|---|
| DNS | That the record is replaced cleanly, and how long OPNsense takes to follow the new name |
| OPNsense | That an alias a rule uses is renamed in place |
| Ubuntu | That the hostname survives a restart on Ubuntu 26.04 |

Even with every part run, no traffic goes through a renamed rule, and no imported or moved instance is tried.
