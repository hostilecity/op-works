# The acceptance session: volumes, services, rebuild and isolation

About two hours, on one throwaway instance and the one that takes over its volume. Much of it is waiting. It gathers what six issues still need from a real server:

| Issue | What the session shows |
|---|---|
| #144 | A request with volumes, Grow, a retire that keeps a volume, attaching it to a new instance, Delete |
| #145 | PostgreSQL and Docker keep their data on a volume, both kinds of backup work from there, and existing data is taken over |
| #146 | A rebuild on a newer image serves the same data, and stops when its backup fails |
| #40 | Check now finds a change made by hand and changes nothing; a secret shows nowhere |
| #41 | PostgreSQL installed from the form, with the app's user and databases |
| #177 | Two instances of one tenant reach each other; another tenant's reaches only what a rule allows |

**You press everything in the console,** on a phone or a computer. **The script looks at the result from your Mac.** It changes the trial instance in three places only (`drift`, `mount`, `backup`), each with its way back. The instance itself refuses each change unless it has the trial's name and this session's mark. The names here are examples.

## Before the session

### What must be done first

- **#368: its pull request, #369, is merged and applied** (`tf-config/bin/tf network apply`). Until then a rebuilt instance may get another address, and step 8 can't tell a fault from that. Step 8 is also #368's own check that a rebuild keeps its address.
- **No change is open** in the tenant you'll use: Activity shows none under **Needs you**, **In progress** or **Needs attention**. A waiting change or an unfinished rename holds everything else there.
- **The Backup bucket passes its test:** Settings › Integrations › Backup bucket.

### Choose the tenant

Use a **public** tenant that has another instance, where another tenant is allowed to reach that instance on port 443. The tenant's Network tab lists its rules. This runbook calls them:

| Here | What it is |
|---|---|
| `team-a` | The tenant you use |
| `neighbour` | The instance already in it |
| `outsider` | An instance of the other tenant, the one the rule lets in |

Write down the addresses of `neighbour` and `outsider`, from the top of their pages.

### Have a newer image ready, but don't promote it

On **Images**, look for a build marked **Candidate** that is newer than the one marked **Default**. If there is none, press **Build now** the day before. **Leave it a candidate until step 7.**

### On your Mac

On the VPN, with your SSH key loaded, in your clone on up-to-date `main`:

```
cd docs/runbooks/acceptance-session
./session.sh setup engineer@console-vm.example.net trial-1
./session.sh secret
```

Use the console's own server in the first command: the script goes through it to reach the trial. `trial-1` is the name you'll give the instance. **Expect** `Ready.`

The second makes a password for this session and puts it on the clipboard. It never shows it. In the console, open **Settings › Service secrets**. Name: `TRIAL_DB_PASSWORD`. Value: paste. **Save.** Then copy something else, so it isn't left on the clipboard.

## While you go

- After each command: `PASS` lines, then `is done`. **`FAIL` is an answer too: carry on.** At `STOP`, see [If it stops](#if-it-stops).
- Every change goes the same way: wait until its page says **Needs you**, read what it changes, **Approve**, wait for **Done**. Allow 5 to 10 minutes for each. If the console asks for a code, give it.
- **Write down each change's number.** It's in the page's address.

## The session

### 1. Request the first instance (15 minutes)

**Instances › Request instance.**

1. **Instance.** Tenant `team-a`, hostname `trial-1`, in your usual domain. A size with 2 GB of memory and a 20 GB disk, or Custom with those.
2. **Volumes.** **Add volume**: `data`, 12 GB.
3. **Services.** Tick **PostgreSQL**. Docker is added with it.
   - Application user: `trial`
   - Databases: `trial_app, trial_app_cache, trial_app_queue, trial_app_cable`
   - Password (name of a saved secret): `TRIAL_DB_PASSWORD`. That's its name, not the password.
   - Store its data on: **data**
   - On Docker's card, Store its files on: **data**
   - Backups: **Daily**, at any time
4. **Review** must say both services are on volume **data**. **Request instance**, then approve.

**You should see** the change end **Done**, with Create trial-1, Check its volumes and Install its services all finished.

On your Mac, with the address from trial-1's page:

```
./session.sh start 192.0.2.10
```

**Expect** all `PASS`: the volume is mounted, both services use it, the user and its four databases are there. It also writes one row, which every later step looks for.

### 2. The secret shows nowhere (5 minutes)

```
./session.sh git
```

Then three copies. For each: click on the page, select all, copy, and run the command beside it.

| Page | Command |
|---|---|
| Step 1's change, with **Technical details** open | `./session.sh page change` |
| The same page, with **Install its services** open and its log loaded | `./session.sh page run-log` |
| **Settings › Service secrets** | `./session.sh page secrets` |

It stops if you copied another page. **Expect** `PASS` each time. **If one says `FOUND`, don't paste that page anywhere.** Paste only the script's line.

### 3. A change made by hand is found (8 minutes)

1. trial-1's **Services** tab: **Check now**. Wait for **In sync**. If it says anything else, write it down and go on.
2. `./session.sh drift on` removes PostgreSQL's container. Its data stays on the volume.
3. **Check now** again. **You should see** **Drifted**, with a number of tasks that would change. Write the number down.
4. `./session.sh drift look`. **Expect** the container still gone: the check changed nothing.
5. `./session.sh drift off` puts it back.
6. **Check now.** **You should see** **In sync**.

Don't press **Check and approve** here: it would put the container back through a change of its own.

### 4. A backup from the volume, and isolation while it runs (10 minutes)

1. trial-1's **PostgreSQL** tab, under Backups: **Back up now**.
2. While it runs, on your Mac, with the addresses of `neighbour` and `outsider`, in that order:

   ```
   ./session.sh isolation 192.0.2.11 198.51.100.10
   ```

   It only tries connections. **Expect** `PASS` on every line: trial-1 and `neighbour` reach each other, `outsider` reaches neither of them on 22, and `outsider` does reach `neighbour` on 443.
3. When the backup is done, press **Test restore**. **You should see** Restore test: **Passed**.

### 5. Grow the volume (10 minutes)

1. On **Disks**, beside `data`: **Grow**. New size: 14 GB. (Once #455 is live, this is on trial-1's own Disks tab.)
2. On the change, tick that trial-1 can be powered off, and approve.
3. When it says **Done**:

   ```
   ./session.sh grown 14
   ```

### 6. Docker waits for its volume (8 minutes)

```
./session.sh mount off
```

It restarts trial-1 as if the volume had gone missing, by changing one line in `/etc/fstab`. Nothing on the volume is touched. **Expect** Docker not started, and nothing written in the volume's place. Then put it back **right away**:

```
./session.sh mount on
```

### 7. Without a backup, a rebuild stops or asks (10 minutes)

**When the backup fails:**

1. **Images**: open the candidate, **Approve and promote**. From now on it's the default for every new instance, as after any promotion.
2. `./session.sh backup off` makes the next backup fail.
3. trial-1's **Settings** tab: Image says **Update available**. **Rebuild**, and **Rebuild** again in the dialog.
4. **You should see** "The backup failed, so trial-1 was not rebuilt." No change was opened. An alert email may come too.
5. `./session.sh backup on`

**When you skip it:**

6. **Your account**: press **Ask again now**. Without this the console may not ask, as one code lasts 8 hours. If the button isn't there, it will ask anyway.
7. trial-1's **Settings** tab: **Retry**, then **Skip the backup**, then **Rebuild**. **You should see** it ask for a code. Give it. A change opens.
8. On that change, once it says **Needs you**: **Reject**. Don't approve it.
9. **Activity › Audit log.** **You should see** a passed code "For rebuilding an instance without its backup", and the change's own entry with `backup: skipped`.

### 8. Rebuild on the newer image (15 minutes)

1. **Settings** tab: **Retry** or **Rebuild**, then **Rebuild**. The backup runs first, and opens the change by itself.
2. On the change, before you approve: open **Technical details** and copy the plan's last line, the one that starts with `Plan:`. The VM must be the only machine replaced, and no disk may be deleted.
3. **Approve.** Wait for **Done**.
4. On your Mac:

   ```
   ./session.sh rebuilt
   ```

**Expect** a new server at the same address, the same volume, and the row from step 1. If it doesn't answer, look at the address on trial-1's page: a different one is a `FAIL` for #368. Write that down.

### 9. Retire it, keeping the volume (7 minutes)

1. **Settings** tab: **Retire**. The dialog must list **Volumes: data** under Kept. Type the name, **Retire**, and approve.
2. On **Disks**, **you should see** `data`, 14 GB, **Unattached**, from trial-1.

### 10. A new instance takes the volume over (20 minutes)

**Request instance** again, as in step 1, but for:

1. **Name:** `trial-2`.
2. **Volumes:** choose `data` under existing volumes, then **Attach**. Also **Add volume**: `extra`, 1 GB.
3. **Services:** the same settings, both stored on **data**. Backups: **Continuous (pgBackRest)**.

When its change is **Done**, with trial-2's address:

```
./session.sh attached 192.0.2.12
```

**Expect** the same volume, never formatted again, the new one beside it, and the row from step 1.

Then on trial-2's **PostgreSQL** tab: **Back up now**, wait, then **Test restore**. **You should see** **Passed**.

### 11. Clean up (25 minutes, all of it from a phone)

One after the other, as each waits for the one before:

1. Retire `trial-2`.
2. On **Disks**, `data`: **Delete**, type its name, approve. This is also #144's check that a volume can be deleted.
3. The same for `extra`.
4. **Settings › Service secrets**: remove `TRIAL_DB_PASSWORD`.
5. On your Mac: `./session.sh clean`
6. In the bucket, trial-1's dumps expire by themselves. trial-2's folder doesn't: `gcloud storage rm --recursive gs://BUCKET/pgbackrest/trial-2`. Read the path twice, as the folders beside it are real backups.

## Paste back

```
./session.sh answers
```

Paste all of it in one message, with:

- the change numbers of steps 1, 5, 8, 9, 10 and 11;
- step 3: the number of tasks that would change, and whether it ended **In sync**;
- step 4 and step 10: whether **Test restore** passed;
- step 7: the sentence you saw, whether it asked for a code, and the words of the two audit entries;
- step 8: the plan's last line, and the two images' names;
- anything that looked wrong.

It holds no password, address, key or error text from your Mac. **Never paste anything else from `out/`.** Each issue then gets its own part, and #41 its delivery note.

## If it stops

- **`didn't work`:** the reason is on the screen, and isn't in the answers. If it says the instance isn't the trial or has no mark, nothing was changed: the address belongs to something else, or the trial was rebuilt since. Stop there. If there was no answer, check the VPN, and that `ssh-add -l` lists your key. Run the same command again.
- **Step 6 stopped halfway:** run `./session.sh mount on`. If it can't get in, retire trial-1: its volume is kept.
- **Step 7 stopped halfway:** run `./session.sh backup on` before anything else.
- **A change says Needs attention:** its page says what is true and has the way on. Copy the sentence. If **Try again** fails too, stop there and paste what you have.
- **You run out of time:** stop after any step. After step 8, #144 and part of #145 are left. Retire the trial when you can.
- **To run it again,** delete the folder `out/`, and use names that weren't used before (`trial-3`, given to `setup` too), since the console remembers the old servers' SSH keys.

## What it doesn't show

- **Add volume and Attach on an instance that exists.** Both volumes here come with a request. Those two buttons are moving to the instance's own Disks tab (#455), and are best tried there.
- **Deleting or detaching an attached volume.** The console refuses that until #386 is built.
- **A new instance of the same name finding its old volume by itself,** as #144 first said. ADR 0017 changed that on 2026-12-19: a volume is attached only when you ask.
- **A rule being added and removed again** between tenants (AC-6.1). Step 4 looks at one that is there already.
- **An imported or moved instance,** or Ubuntu.
