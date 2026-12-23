#!/bin/bash
# The acceptance session's checks, one per command: docs/runbooks/acceptance-session.md. It looks at the trial instance
# over SSH and says PASS or FAIL; everything that makes, changes or removes an instance is pressed in the console. It
# changes the instance only in drift, mount and backup, and each has its way back. What it finds goes in
# out/answers.txt, with no password, address or key in it. Runs with macOS's own bash 3.2.
set -euo pipefail
umask 077
export LC_ALL=C
cd "$(dirname "$0")"

KIT=$PWD
OUT=$KIT/out
ANSWERS=$OUT/answers.txt
STEP=${1:-}

say() { printf '%s\n' "$*"; }
# URLs and IP addresses are left out: the answers are pasted into issues.
hide() { sed -E -e 's#https?://[^ "]*#<address>#g' -e 's/([0-9]{1,3}\.){3}[0-9]{1,3}/<ip>/g'; }
note() { printf '%s\n' "$*" | hide | tee -a "$ANSWERS"; }
# To the error output, so it is seen when a value is being read too.
stop() { if [ -d "$OUT" ]; then note "STOP  $STEP: $*" >&2; else say "STOP  $STEP: $*" >&2; fi; exit 1; }
# check <what> <found> <expected>
check() { if [ "$2" = "$3" ]; then note "PASS  $STEP: $1"; else note "FAIL  $STEP: $1: found '${2:-nothing}', expected '$3'"; fi; }
done_() { say; say "$STEP is done. $*"; }

saved() { [ -s "$OUT/$1" ] || stop "$2"; cat "$OUT/$1"; }
host_name() { case $1 in '' | -* | *[!A-Za-z0-9.@:_-]*) stop "'$1' isn't an address" ;; esac; }

# on <address> <command> [arguments]: guest.sh on the instance, as root. The instance's host keys are this session's own,
# as a rebuild changes them; the jump host's is yours, as always.
on() {
  local address=$1
  shift
  ssh -o BatchMode=yes -o ConnectTimeout=10 -o LogLevel=ERROR -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="\"$OUT/known_hosts\"" \
    -J "$JUMP" "engineer@$address" sudo -n sh -s -- "$@" < "$KIT/guest.sh"
}
ask() { GOT=$(on "$@" 2> "$OUT/ssh.log") || stop "$2 didn't work: $(tail -n 1 "$OUT/ssh.log")"; }
# A fact by name, from the last reading or, with a file, from an earlier one.
fact() { sed -n "s/^$1=//p" "${2:-$OUT/now}"; }
look() { ask "$ADDRESS" facts; printf '%s\n' "$GOT" > "$OUT/now"; }
kept() { check "the row written at the start is there" "$(fact kept)" "$(saved mark 'run start first')"; }
same_volume() { check "volume data is the same filesystem, never formatted again" "$(fact data_uuid)" "$(fact data_uuid "$OUT/first")"; }
placed() {
  check "volume data is mounted at /srv/data" "$(fact data_mounted)" yes
  check "Docker keeps its data on it" "$(fact docker_root) $(fact docker_driver)" "/srv/data/docker overlay2"
  check "PostgreSQL keeps its data on it" "$(fact postgres_data)" /srv/data/postgresql/17
  check "PostgreSQL is running" "$(fact postgres)" running
}
# Waits until the instance answers, on another boot than $1.
another_boot() {
  local tries=0 boot
  say "Waiting for the instance to come back..."
  until boot=$(on "$ADDRESS" boot 2> /dev/null) && [ -n "$boot" ] && [ "$boot" != "$1" ]; do
    tries=$((tries + 1))
    [ "$tries" -lt 40 ] || stop "it didn't come back within ten minutes: look at its console in ESXi's host client"
    sleep 5
  done
}

case $STEP in
  setup)
    host_name "${2:-}"
    mkdir -p "$OUT"
    printf '%s\n' "$2" > "$OUT/jump"
    ssh -o BatchMode=yes -o ConnectTimeout=10 "$2" true || stop "the console's server didn't answer: is the VPN on, and the SSH key loaded?"
    say "Ready."
    exit 0
    ;;
  answers) [ -s "$ANSWERS" ] || stop "nothing recorded yet"; cat "$ANSWERS"; exit 0 ;;
  clean)
    rm -f "$OUT/secret" "$OUT/known_hosts"
    say "The trial password is gone from this Mac. The answers stay in out/answers.txt."
    exit 0
    ;;
  secret | git | page | start | drift | isolation | grown | mount | backup | rebuilt | attached) ;;
  *) say "Commands: setup secret start git page drift isolation grown mount backup rebuilt attached answers clean"; exit 2 ;;
esac
JUMP=$(saved jump "run setup first")
ADDRESS=
case $STEP in
  drift | isolation | grown | mount | backup | rebuilt) ADDRESS=$(saved address "run start first") ;;
esac

case $STEP in
  # A password only this session uses. It goes on the clipboard, never on the screen, and git and page look for it.
  secret)
    [ -s "$OUT/secret" ] || openssl rand -hex 20 > "$OUT/secret"
    tr -d '\n' < "$OUT/secret" | pbcopy
    done_ "The trial password is on the clipboard. Paste it as the value of TRIAL_DB_PASSWORD, and nowhere else."
    ;;
  start)
    host_name "${2:-}"
    ADDRESS=$2
    [ -s "$OUT/mark" ] || printf 'kept-%s\n' "$(openssl rand -hex 4)" > "$OUT/mark"
    ask "$ADDRESS" mark "$(cat "$OUT/mark")"
    printf '%s\n' "$ADDRESS" > "$OUT/address"
    look
    cp "$OUT/now" "$OUT/first"
    note "Session started $(date -u '+%Y-%m-%d %H:%M UTC')"
    placed
    check "the app's user is there" "$(fact user)" trial
    check "its four databases are there, and are its own" "$(fact databases)" "trial_app trial_app_cable trial_app_cache trial_app_queue"
    kept
    done_ "Next: ./session.sh git"
    ;;
  # The password in anything pushed: main, and the branches of the console's changes. git reads it from the file.
  git)
    saved secret "run secret first" > /dev/null
    cd "$KIT/../../.." # git looks only under the folder it is run in
    git fetch --quiet origin || stop "git fetch failed"
    refs=$(git for-each-ref --format='%(refname)' refs/remotes/origin/main 'refs/remotes/origin/console/change-*')
    [ -n "$refs" ] || stop "no branch to look in"
    named=$(git grep -l -F TRIAL_DB_PASSWORD origin/main -- '*.services.yml' | grep -c . || true)
    check "main names the secret" "$([ "$named" -gt 0 ] && echo yes || echo no)" yes
    found=0
    # shellcheck disable=SC2086 # refs, one word each
    git grep -q -F -f "$OUT/secret" $refs -- || found=$?
    [ "$found" -le 1 ] || stop "git grep failed"
    check "its value is in no pushed file" "$([ "$found" = 1 ] && echo absent || echo FOUND)" absent
    done_ "Next: copy each page the runbook names, and ./session.sh page <its name>"
    ;;
  page)
    [ -n "${2:-}" ] || stop "say which page: ./session.sh page run-log"
    case $2 in *[!a-z-]*) stop "a page's name is lowercase letters and dashes" ;; esac
    saved secret "run secret first" > /dev/null
    pbpaste > "$OUT/page"
    lines=$(grep -c . "$OUT/page" || true)
    found=absent
    if grep -q -F -f "$OUT/secret" "$OUT/page"; then found=FOUND; fi
    rm -f "$OUT/page"
    [ "$lines" -ge 5 ] || stop "the clipboard doesn't hold a page: click on the page, select all, copy, then run this again"
    check "the password isn't on the page $2 ($lines lines looked at)" "$found" absent
    ;;
  drift)
    case ${2:-} in
      on)
        ask "$ADDRESS" drift-on
        look
        check "the container is gone" "$(fact postgres)" none
        done_ "Press Check now in the console: it must say Drifted."
        ;;
      look)
        look
        check "Check now changed nothing: the container is still gone" "$(fact postgres)" none
        done_ "Next: ./session.sh drift off"
        ;;
      off)
        ask "$ADDRESS" drift-off
        look
        check "PostgreSQL is running again" "$(fact postgres)" running
        kept
        done_ "Press Check now again: it must say In sync."
        ;;
      *) stop "say on, look or off" ;;
    esac
    ;;
  # Two instances of one tenant reach each other; one of another tenant reaches only what a rule allows.
  isolation)
    neighbour=${2:-} other=${3:-}
    host_name "$neighbour"
    host_name "$other"
    result=0
    JUMP=$JUMP "$KIT/../../../tf-config/test-tenants/check.sh" "$ADDRESS" "$neighbour" "$other" > "$OUT/isolation" 2>&1 || result=$?
    sed -e "s/$ADDRESS/trial/g" -e "s/$neighbour/neighbour/g" -e "s/$other/other-tenant/g" "$OUT/isolation" | hide | tee -a "$ANSWERS"
    check "every line above is a PASS" "$result" 0
    allowed=no
    if ssh -o BatchMode=yes -o ConnectTimeout=10 -J "$JUMP" "engineer@$other" "timeout 5 bash -c '</dev/tcp/$neighbour/443'" > /dev/null 2>&1; then allowed=yes; fi
    check "the other tenant reaches the neighbour on 443, which a rule allows" "$allowed" yes
    done_
    ;;
  grown)
    case ${2:-} in '' | *[!0-9]*) stop "give the new size in GB: ./session.sh grown 14" ;; esac
    look
    size=$(fact data_gb)
    before=$(fact data_gb "$OUT/first")
    # ext4 keeps a few percent for itself.
    check "volume data's filesystem grew to about $2 GB (it was $before, it is $size)" \
      "$(awk -v now="$size" -v was="$before" -v want="$2" 'BEGIN { print (now > was && now > want * 0.93 && now <= want) ? "yes" : "no" }')" yes
    check "the instance was off and on again" "$([ "$(fact boot)" != "$(fact boot "$OUT/first")" ] && echo yes || echo no)" yes
    same_volume
    placed
    kept
    done_
    ;;
  mount)
    case ${2:-} in
      off)
        ask "$ADDRESS" boot
        boot=$GOT
        say "Restarting it with its volume missing. Docker waits up to a minute and a half for it."
        ask "$ADDRESS" mount-off
        another_boot "$boot"
        tries=0
        while :; do
          ask "$ADDRESS" mount-look
          printf '%s\n' "$GOT" > "$OUT/now"
          [ "$(fact jobs)" != 0 ] || break
          tries=$((tries + 1))
          [ "$tries" -lt 40 ] || break
          sleep 5
        done
        check "the volume isn't mounted" "$(fact data_mounted)" no
        check "Docker didn't start without it" "$([ "$(fact docker)" = active ] && echo started || echo waited)" waited
        check "nothing was written where the volume belongs" "$(fact under)" 0
        done_ "Now: ./session.sh mount on"
        ;;
      on)
        ask "$ADDRESS" mount-on
        look
        placed
        same_volume
        kept
        done_
        ;;
      *) stop "say off or on" ;;
    esac
    ;;
  backup)
    case ${2:-} in
      off) ask "$ADDRESS" backup-off; done_ "The next backup fails. Press Rebuild in the console." ;;
      on) ask "$ADDRESS" backup-on; done_ "Backups work again." ;;
      *) stop "say off or on" ;;
    esac
    ;;
  rebuilt)
    # The new server has new host keys. Only this session's own file forgets the old ones.
    rm -f "$OUT/known_hosts"
    look
    check "it is a new server, at the same address" "$([ "$(fact machine)" != "$(fact machine "$OUT/first")" ] && echo new || echo old)" new
    check "it kept its name" "$(fact hostname)" "$(fact hostname "$OUT/first")"
    same_volume
    placed
    check "its databases are there" "$(fact databases)" "$(fact databases "$OUT/first")"
    kept
    done_
    ;;
  attached)
    host_name "${2:-}"
    ADDRESS=$2
    rm -f "$OUT/known_hosts"
    look
    check "it is another instance" "$([ "$(fact hostname)" != "$(fact hostname "$OUT/first")" ] && echo yes || echo no)" yes
    same_volume
    check "the new volume extra is mounted at /srv/extra" "$(fact extra_mounted)" yes
    placed
    check "the databases came with the volume" "$(fact databases)" "$(fact databases "$OUT/first")"
    kept
    done_
    ;;
esac
