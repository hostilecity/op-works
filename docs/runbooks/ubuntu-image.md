# The first Ubuntu 26.04 image

What to check before the console's first Ubuntu build (UBI-TEMPLATE, #166), and what to do if it stops. The first build on the ESXi host was on 2026-12-26. In CI the same template installs, and its clone starts, on every pull request that changes it.

**Its family is on since 2026-12-27.** A build that passed every check can be approved on Images. One from before the baseline check can't: build it again. The recorded acceptance of a first real instance is UBI-ACCEPT (#172).

## Before the first build

1. **Room on the datastore.** ESXi's host client: Storage, datastore1. **Expect:** about 40 GB free or more: up to 22 GB for this build, and 13 GB if a Debian one runs beside it. The console doesn't check the datastore, and a full one can stop other instances.
2. **The guest ID.** Virtual Machines, Create / Register VM, Create a new virtual machine, Next. Choose Linux. **Expect:** the version list has "Ubuntu Linux (64-bit)". Then Cancel.
3. **The network.** If `IMAGE_BUILD_NETWORK` is set, that tenant needs the two Ubuntu rules in [image-tenant.md](image-tenant.md). If not, builds are on Protected Network. This looks from lb, which is on it. On the VPN:

   ```
   ssh engineer@lb.hostilecity.net 'for at in archive.ubuntu.com/80 security.ubuntu.com/80 1.ntp.ubuntu.com/4460 ntp-bootstrap.ubuntu.com/4460; do timeout 8 bash -c "exec 3<>/dev/tcp/$at" 2>/dev/null && echo "ok $at" || echo "FAIL $at"; done'
   ```

   **Expect:** four `ok` lines. A `FAIL` on 80 stops the install. One on 4460 leaves the clock without NTS. From the second build on, the console tries the network by itself: it needs an Ubuntu image for that.

4. **Room on the worker.** The build stops at once, saying so, when the worker's volume has less than 20 GB free.

## Start it

**Images**, **Build now** on Ubuntu 26.04 LTS. It isn't in Sunday's schedule, and its image can't be used for instances. If Debian is building, wait for that. A Debian build started later runs beside it.

"Build didn't start" on the card links to the reason.

## When to start it

- **Not when a Debian build is due before this one can end.** Allow several hours. So not on a Saturday evening ET: Sunday's schedule starts at 03:00 UTC, which is Saturday 10pm in New York, 11pm in summer.
- **Not when you want to deploy the console soon.** A running image build holds a deploy back until it ends.

## While it installs

**Keep the VM's screen open in ESXi's host client** until the build's log says "Connected to SSH!", usually within 25 minutes. The VM is called `ubuntu2604-<year>-w<week>`. If the installer stops, only its screen says why. The console waits up to an hour, then deletes the VM.

If the screen shows an error or asks something, save a picture of it and post it on #166.

## If it stops

| The build says | Look at |
|---|---|
| "the install didn't finish" | The screen. Most likely the network can't reach `archive.ubuntu.com` or `security.ubuntu.com` on port 80, or the preseed server |
| "configSpec.guestId" | ESXi refuses the guest ID. Nothing was installed |
| "it got no address" in the test boot | The image's network settings are for cards named `en…`, such as `ens192`. A card named `eth0` gets no network |
| "couldn't check that the user data was written over" | The build's log. The image isn't kept: build again |
| "failed the Baseline gate" | What it names, such as "snapd installed" or "source resolute-backports". The image differs from `images/baselines/ubuntu2604.yml`: post it on #168 |
| "the clock isn't set by its time source yet" | Whether the network reaches Ubuntu's time servers on port 4460 (step 3 above) |
| "The first boot didn't end within 10 minutes" | The build's log, just below it |
| "the host can still read the user data" | Post it on #166. Don't use the image |

## Old ISOs

Packer leaves each ISO on the datastore, 2.7 GB for each Ubuntu release (26.04.1, 26.04.2). When no build is running, delete the old ones: Storage, datastore1, Datastore browser, `packer_cache`. The newest is used again. One deleted by mistake is only uploaded again.
