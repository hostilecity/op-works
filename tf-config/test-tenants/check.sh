#!/usr/bin/env bash
# ACCESS-SEGMENTS-SPIKE, runbook step 8 (docs/runbooks/tenant-spike.md): what the scratch VMs can and can't reach, via the
# console VM as the jump host. Prints PASS or FAIL per check and exits 1 if any check didn't come out as expected.
#
#   JUMP=engineer@console-vm.hostilecity.net ./check.sh <a1 address> <m1 address> <b1 address> [granted]
#
# With "granted" (after applying the firewall root with grant_b_to_a=true), b1 is expected to reach a1 on 22.
set -uo pipefail

: "${JUMP:?set JUMP, e.g. engineer@console-vm.hostilecity.net}"
a1=${1:?a1 address} m1=${2:?m1 address} b1=${3:?b1 address} granted=${4:-}
user=${SPIKE_USER:-engineer}
failed=0

# KNOWN_HOSTS, when set, is a file of its own for the VMs' host keys, so scratch VMs' leave nothing in yours.
known=()
[ -z "${KNOWN_HOSTS:-}" ] || known=(-o "UserKnownHostsFile=\"$KNOWN_HOSTS\"")

on() { ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new ${known[@]+"${known[@]}"} -J "$JUMP" "$user@$1" "$2" > /dev/null 2>&1; }
reach() { on "$1" "timeout 5 bash -c '</dev/tcp/$2/$3'"; }

expect() { # want(yes|no) description command…
  local want=$1 what=$2; shift 2
  "$@"
  local status=$?
  # 255 is ssh's own failure (jump host, rule, address, host key): no answer at all, never a "no".
  if [ "$status" -eq 255 ]; then echo "ERROR $what (ssh failed: check JUMP, the address and the SSH rule)"; failed=1; return; fi
  if [ "$status" -eq 0 ]; then got=yes; else got=no; fi
  if [ "$got" = "$want" ]; then echo "PASS  $what"; else echo "FAIL  $what (expected $want, got $got)"; failed=1; fi
}

# Every VM must answer over ssh first, or every "can't reach" below would pass for the wrong reason.
for vm in "$a1" "$m1" "$b1"; do expect yes "$vm answers over ssh" on "$vm" true; done
[ "$failed" -eq 0 ] || { echo "Stopping: fix ssh to the scratch VMs first."; exit 1; }

expect yes "a1 reaches m1 on 22 (same tenant, never through OPNsense)" reach "$a1" "$m1" 22
expect yes "m1 reaches a1 on 22" reach "$m1" "$a1" 22
if [ "$granted" = granted ]; then
  expect yes "b1 reaches a1 on 22 (the pass rule)" reach "$b1" "$a1" 22
  expect no "b1 still can't reach m1 on 22 (the rule names a1 only)" reach "$b1" "$m1" 22
else
  expect no "b1 can't reach a1 on 22 (other tenant, no grant)" reach "$b1" "$a1" 22
fi
expect no "a1 can't reach b1 on 22 (other tenant)" reach "$a1" "$b1" 22
for vm in "$a1" "$m1" "$b1"; do
  expect yes "$vm resolves deb.debian.org" on "$vm" "getent hosts deb.debian.org"
  expect yes "$vm reaches deb.debian.org on 80" on "$vm" "curl -4 -sf -m 10 -o /dev/null http://deb.debian.org/debian/dists/trixie/Release"
  expect no "$vm can't reach the ESXi host's client (10.27.0.11:443)" reach "$vm" 10.27.0.11 443
  expect no "$vm has no IPv6 default route" on "$vm" "ip -6 route show default | grep -q ."
done
exit $failed
