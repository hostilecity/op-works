# Volume detach spike

One throwaway VM, about 25 minutes. It tries what [VOLUME-DELETE-ATTACHED](../backlog/specs/volume-delete-attached.md) (#386) rests on: the console takes a volume off a running instance through the vSphere API, keeping its file, and a later Delete removes the file.

**It can't touch a real instance.** It is the [rename spike](rename-and-volume-delete-spike.md)'s kit with four more steps: its own state on your Mac, fixed names (`spike-new`, the folder `volumes/spike-rename`), and a plan before every apply.

## Before you start

On your Mac, on the VPN, everything the rename spike needed: Terraform 1.17 and `jq`, your clone on up-to-date `main` with `tf-config/terraform.tfvars`, the SSH key loaded, and the Debian image's `.ova`. Also:

- **The console's own ESXi user and password.** The user is in the console: Settings › Integrations › ESXi host. The console can't show the password, so take it from where you keep it. You type it in the window; the kit never saves it. **After two refusals, stop and check the password:** ESXi locks an account after several, and this is the console's own.
- That page's certificate fingerprint. The kit asks you to compare it.
- In ESXi's host client, no `spike-old` or `spike-new` under **Virtual Machines**, and no `spike-rename` folder under **datastore1 › volumes**.

**While a step runs:** don't press Ctrl-C, close the window or close the Mac's lid.

## Run it

```
cd tf-config/test-rename
./spike.sh setup /path/to/image.ova
./spike.sh volumes
./spike.sh detach
./spike.sh attach
./spike.sh detach
./spike.sh delete
./spike.sh clean
./spike.sh answers
```

One at a time. Each ends with `is done` and names the next. **`FAIL`** is an answer too: carry on. **`STOP`**: see below.

| Step | What it does |
|---|---|
| `volumes` | Makes the VM with two volumes, `data` and `keep`, and puts a file on each |
| `detach` | Checks that a volume in use isn't unmounted, unmounts `data`, takes its disk off, then asks Terraform what it would do |
| `attach` | Attaches `data` again, and checks its file is still on it. You can skip this one and the second `detach` |
| `delete` | Deletes `data`'s file with Terraform, then tries again twice, once as if the first try had been cut short |

`keep` must stay mounted, with its label and its file, all the way through.

**If `detach` says the role lacks `VirtualMachine.Config.RemoveDisk`,** that is the first answer, and nothing was changed. In ESXi's host client: **Manage › Security & users › Roles**, edit the console's role, and tick `VirtualMachine.Config.RemoveDisk`. The role covers every VM on the host, so this lets the console take a disk off any of them, not only the spike's. Save, and run `./spike.sh detach` again. The console will need this permission anyway, so leave it on.

## Afterwards

1. In the host client, check that `spike-new` isn't listed. In the datastore browser, delete the empty folder `volumes/spike-rename`.
2. Paste what `answers` printed into #386. It holds no password, user, address, plan or state. Never paste anything else from `out/`.

## If it stops

Run `./spike.sh answers` and copy it, then `./spike.sh clean`. Nothing needs to be run again until you hear back.

If `clean` stops too, or a VM is left, follow [Remove it by hand](rename-and-volume-delete-spike.md#remove-it-by-hand).

## What it doesn't show

- An imported or a moved instance.
- Terraform signed in as the console: it uses the login in `terraform.tfvars`. Only the detach is asked as the console's user.
- The worker's own code. It will send the request in `tf-config/test-rename/detach.xml`, the one this kit sends.
