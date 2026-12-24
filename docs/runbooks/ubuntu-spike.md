# Ubuntu 26.04 spike

One session that builds Ubuntu 26.04 on the ESXi host, starts one clone and writes down what the real image needs ([UBI-SPIKE](../backlog/specs/ubi-spike.md), #163). **Nobody has run it yet.** If a step stops, that is an answer too.

About 1.5 to 2.5 hours, nearly all of it waiting. Your VPN's upload speed decides: 2.7 GB goes to the ESXi host, and the image comes back and goes up once more.

**It can't touch a real instance or Terraform state.** Its VMs are called `spike-ubuntu2604-` and six random characters. It has a state of its own on your Mac, and `clean` removes only the names it wrote down.

## Before you start

On your Mac, on the VPN:

- Packer 1.10 or newer, Terraform 1.9 or newer, and Ansible. `gpg` if you have it: it checks Ubuntu's signature.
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
- **"not sure whether Protected Network reaches":** it looks from lb, the load balancer. Name another VM on that network with `--from user@host`.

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

**Expect:** `Everything the spike made is gone.` It keeps `answers.txt`. Run it again if it stops, for example when the VPN dropped.
