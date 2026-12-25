# Ubuntu 26.04 spike

**You probably don't need this.** CI now does the same install, clone and checks in a VM on GitHub, in 12 to 16 minutes and with nothing for you to do. [UBI-SPIKE](../backlog/specs/ubi-spike.md#answers) has its answers. To run it again: Actions, Ubuntu spike, Run workflow.

Only the ESXi host can answer the rest, and the console's first Ubuntu build answers nearly all of that ([what is left](../backlog/specs/ubi-spike.md#what-is-left-for-the-esxi-host)). Three looks take five minutes and save that build a surprise. None changes anything:

1. **The guest ID.** In ESXi's host client: Virtual Machines, Create / Register VM, Create a new virtual machine, Next. Choose Linux as the guest OS family. **Expect:** the version list has "Ubuntu Linux (64-bit)", which is `ubuntu64Guest`. Then Cancel.
2. **Room on the datastore.** In the host client: Storage, datastore1. **Expect:** 25 GB free or more. The console doesn't check this, and a full datastore can stop other VMs.
3. **What the network lets through.** This looks from lb, on Protected Network, so it counts only while `IMAGE_BUILD_NETWORK` is unset. On the VPN:

   ```
   ssh engineer@lb.hostilecity.net 'for at in archive.ubuntu.com/80 security.ubuntu.com/80 1.ntp.ubuntu.com/4460 ntp-bootstrap.ubuntu.com/4460; do timeout 8 bash -c "exec 3<>/dev/tcp/$at" 2>/dev/null && echo "ok $at" || echo "FAIL $at"; done'
   ```

   **Expect:** four `ok` lines. A `FAIL` on 80 stops the install. One on 4460 leaves chrony without NTS, so OPNsense must allow it.

   If `IMAGE_BUILD_NETWORK` is set, builds are on that tenant's network, with rules of its own, and this says nothing about it. The tenant then needs rules for `archive.ubuntu.com` and `security.ubuntu.com` on port 80 ([image-tenant.md](image-tenant.md) has Debian's). The time servers are already allowed from every tenant.

Post what you saw on #163. The rest of this page is the whole hand run, for when the console's build can't be used.

## The hand run

One session that builds Ubuntu 26.04 on the ESXi host, starts one clone and writes down what the real image needs (#163). **Nobody has run it yet.** If a step stops, that is an answer too.

About 1.5 to 2.5 hours, nearly all of it waiting. Your VPN's upload speed decides: 2.7 GB goes to the ESXi host, and the image comes back and goes up once more.

**It can't touch a real instance or Terraform state.** Its VMs are called `spike-ubuntu2604-` and six random characters. It has a state of its own on your Mac, and `clean` removes only the names it wrote down.

## Before you start

On your Mac, on the VPN:

- Packer 1.10 or newer, Terraform 1.9 or newer, and Ansible.
- `brew install xorriso gnupg`. The first makes the installer's small CD, more surely than macOS itself does. The second checks Ubuntu's signature.
- Your SSH key loaded: `ssh engineer@lb.hostilecity.net` signs in.
- Your usual clone of op-works, on `main`, up to date. Its `tf-config/terraform.tfvars` holds the vSphere login.
- 15 GB free on the Mac.

It uses **Protected Network**, as Debian's builds do. The VM never needs to reach your Mac: its installer's answers are on a small CD of their own.

## The steps

```
cd images/spike-ubuntu2604
./spike.py preflight
```

**Expect:** `Ready.` It changes nothing on the ESXi host. Fix each `MISSING` line and run it again. `not sure` doesn't stop you.

- **"doesn't trust the ESXi host's certificate":** if you expect that, add `--insecure` to `preflight`, `build`, `clone` and `clean`.
- **"SSH to engineer@lb.hostilecity.net":** it looks at the network from lb, the last instance still on it. The build needs the same way in, so this must work. To look from another VM there, add `--from user@host`.

Then one after the other:

| Command | About | What you see |
|---|---|---|
| `./spike.py build` | 45 to 90 minutes | Packer's lines. It is quiet for 10 to 25 minutes while Ubuntu installs |
| `./spike.py clone` | 5 to 15 minutes | `The clone is up.` |
| `./spike.py check` | 10 minutes | It restarts the clone once, then tries the hardening role |
| `./spike.py collect` | Seconds | `Written:` and the file's path |

Keep the Mac's lid open and the VPN on. Ctrl-C is safe: wait until it says `Stopped.`

## If the build seems stuck

After 30 quiet minutes, open `out/screens/build.png`, the VM's screen from the last minute, or its console in ESXi's host client. If the installer asks something or shows an error, save the picture and press Ctrl-C.

If any step stops, still run `collect`, then `clean`.

## Paste it back

```
pbcopy < out/answers.txt
```

Read it through once, then paste all of it as a comment on #163. Passwords, addresses, keys and IDs are taken out. **Don't post other files from `out/`,** which still have them. Add the picture if the build got stuck, after a look at what it shows.

## Clean up

```
./spike.py clean
```

Save anything you want from `out/screens/` first: this deletes it.

**Expect:** `Everything the spike made is gone.` If you closed the window during a build, also look in ESXi's datastore browser, `packer_cache`, for a small `packer….iso` from today, and delete it. It keeps `answers.txt`. Run it again if it stops, for example when the VPN dropped.
