#!/usr/bin/env bash
# ACCESS-SEGMENTS-SPIKE helpers for the calls the pinned provider doesn't cover (docs/runbooks/tenant-spike.md).
# Reads OPNSENSE_URL, OPNSENSE_API_KEY and OPNSENSE_API_SECRET from the environment and never prints the key or secret.
# Every response is printed and saved under ./spike-out/ (ignored), so the findings can quote them.
#
#   ./opnsense-api.sh assignment-model            # step 5: what an assignment's fields are called (GET get)
#   ./opnsense-api.sh assign <device> <name> <gateway/prefix>   # step 5: add_item, reconfigure, then read it back
#   ./opnsense-api.sh assignments                 # every assignment, to find the optN it got
#   ./opnsense-api.sh kea-enable <optN> [optN…]   # step 6: Kea DHCPv4 on these interfaces only, then reconfigure
#   ./opnsense-api.sh leases                      # step 6: Kea's leases
#   ./opnsense-api.sh kea-disable                 # step 9: Kea off, listening nowhere, as before the spike
#   ./opnsense-api.sh unassign <id>               # step 9: the id as spike-out/assignments.json names the item
set -euo pipefail

: "${OPNSENSE_URL:?set OPNSENSE_URL, e.g. https://10.27.0.1}"
: "${OPNSENSE_API_KEY:?set OPNSENSE_API_KEY}"
: "${OPNSENSE_API_SECRET:?set OPNSENSE_API_SECRET}"
out=spike-out
mkdir -p "$out"

api() { # method path [json]
  local method=$1 path=$2 body=${3:-}
  local args=(-sS --fail-with-body -X "$method")
  [ -n "${OPNSENSE_CA:-}" ] && args+=(--cacert "$OPNSENSE_CA")
  # Only a request with a body says it's JSON: OPNsense answers 400 "Invalid JSON syntax" to a GET that claims JSON
  # with nothing in it.
  [ -n "$body" ] && args+=(-H 'Content-Type: application/json' --data "$body")
  # The key and secret go to curl on stdin, so they never appear in the process list.
  curl -K - "${args[@]}" "$OPNSENSE_URL/api/$path" <<< "user = \"$OPNSENSE_API_KEY:$OPNSENSE_API_SECRET\""
}

save() { # name, reads stdin
  tee "$out/$1.json"
  echo
}

case "${1:-}" in
  assignment-model)
    api GET interfaces/assignment/get | save assignment-model ;;
  assign)
    device=${2:?device, e.g. vlan02} name=${3:?name, e.g. t_scratch1} cidr=${4:?gateway/prefix, e.g. 10.27.192.1/28}
    [[ $device =~ ^vlan[0-9]+(\.[0-9]+)?$ ]] || { echo "$device isn't a VLAN device" >&2; exit 2; }
    [[ $name =~ ^[a-z][a-z0-9_]*$ ]] || { echo "$name: use lower case letters, digits and _" >&2; exit 2; }
    [[ $cidr =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]] || { echo "$cidr isn't a.b.c.d/nn" >&2; exit 2; }
    # The 26.7 model's own field names (spike-out/assignments.json, 2026-12-11): the device is "if", a static address
    # is type4 "staticv4" with ipaddr as address/prefix. config.xml's names (device, ipaddr + subnet) were refused.
    body=$(printf '{"interface":{"if":"%s","descr":"%s","enable":"1","type4":"staticv4","ipaddr":"%s"}}' "$device" "$name" "$cidr")
    echo "request: $body" | tee "$out/assign-$name-request.txt"
    start=$(date +%s)
    api POST interfaces/assignment/add_item "$body" | save "assign-$name"
    api POST interfaces/assignment/reconfigure '{}' | save "assign-$name-reconfigure"
    echo "took $(( $(date +%s) - start ))s" | tee -a "$out/assign-$name-request.txt"
    api GET interfaces/assignment/search_item | save assignments ;;
  assignments)
    api GET interfaces/assignment/search_item | save assignments ;;
  kea-enable)
    shift
    [ $# -gt 0 ] || { echo "name the scratch interfaces (optN)" >&2; exit 2; }
    for ifname in "$@"; do [[ $ifname =~ ^opt[0-9]+$ ]] || { echo "$ifname isn't optN" >&2; exit 2; }; done
    api GET kea/dhcpv4/get | save kea-before
    list=$(IFS=,; echo "$*")
    api POST kea/dhcpv4/set "{\"dhcpv4\":{\"general\":{\"enabled\":\"1\",\"interfaces\":\"$list\"}}}" | save kea-set
    api POST kea/service/reconfigure '{}' | save kea-reconfigure
    api GET kea/service/status | save kea-status ;;
  kea-disable)
    api POST kea/dhcpv4/set '{"dhcpv4":{"general":{"enabled":"0","interfaces":""}}}' | save kea-disable
    api POST kea/service/reconfigure '{}' | save kea-disable-reconfigure
    api GET kea/service/status | save kea-status-after ;;
  leases)
    api GET kea/leases4/search | save kea-leases ;;
  unassign)
    ifname=${2:?the id spike-out/assignments.json names the item by}
    [[ $ifname =~ ^[A-Za-z0-9-]+$ ]] || { echo "$ifname isn't an id" >&2; exit 2; }
    # add_item locks a new assignment ("lock":"1"); del_item refuses a locked one, so clear the lock first.
    api POST "interfaces/assignment/set_item/$ifname" '{"interface":{"lock":"0"}}' | save "unassign-$ifname-unlock"
    api POST "interfaces/assignment/del_item/$ifname" '{}' | save "unassign-$ifname"
    api POST interfaces/assignment/reconfigure '{}' | save "unassign-$ifname-reconfigure" ;;
  *)
    sed -n '2,14p' "$0"; exit 2 ;;
esac
