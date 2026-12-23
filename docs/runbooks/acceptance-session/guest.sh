#!/bin/sh
# Runs on the trial instance as root, sent over SSH by session.sh: docs/runbooks/acceptance-session.md. It reads what a
# step needs to know, one "key=value" a line, and makes the few changes the session asks for, each of which it can undo.
# Every change comes with the trial's name and the session's mark, and is refused on any instance that isn't both.
# It never reads a secret: no password, key or token is opened or printed.
set -eu

compose=/home/engineer/docker-compose
key=/etc/op-works-backup/writer.json
real='LABEL=opw-data /srv/data ext4 defaults,nofail 0 2'
broken='LABEL=opw-absent /srv/data ext4 defaults,nofail 0 2'

marked=/etc/op-works-acceptance

fail() { echo "guest: $*" >&2; exit 1; }
sql() { docker exec --user postgres postgres psql --no-psqlrc --tuples-only --no-align --set ON_ERROR_STOP=1 --dbname "$1" --command "$2"; }
or() { "$@" 2> /dev/null || echo none; }
one_line() { tr '\n' ' ' | sed 's/ *$//'; }
fs_gb() { df -B1 --output=size "$1" | tail -n 1 | awk '{ printf "%.1f", $1 / 1073741824 }'; }

short_name() { hostname | cut -d . -f 1; }
named() {
  case "$1" in *[!a-z0-9-]* | '') fail "no trial name was given" ;; esac
  case "$2" in *[!a-z0-9-]* | '') fail "no mark was given" ;; esac
  [ "$(short_name)" = "$1" ] || fail "this instance isn't $1: nothing was changed"
}
# Only the trial that start marked: an address can belong to another instance by now.
trial() {
  named "$1" "$2"
  [ "$(cat "$marked" 2> /dev/null)" = "$2" ] || fail "this instance doesn't carry the session's mark: nothing was changed"
}

# A volume's filesystem id, size and mount: the id stays the same as long as nobody formats it again.
volume() {
  if findmnt -rn -S "LABEL=opw-$1" --mountpoint "/srv/$1" > /dev/null; then
    echo "$1_mounted=yes"
    echo "$1_uuid=$(findmnt -rno UUID --mountpoint "/srv/$1")"
    echo "$1_gb=$(fs_gb "/srv/$1")"
  else
    echo "$1_mounted=no"
  fi
}

facts() {
  echo "hostname=$(short_name)"
  echo "boot=$(cat /proc/sys/kernel/random/boot_id)"
  echo "machine=$(cat /etc/machine-id)"
  volume data
  volume extra
  echo "docker_root=$(or docker info --format '{{.DockerRootDir}}')"
  echo "docker_driver=$(or docker info --format '{{.Driver}}')"
  echo "postgres=$(or docker inspect --format '{{.State.Status}}' postgres | tail -n 1)"
  echo "postgres_data=$(or docker inspect --format '{{range .Mounts}}{{if eq .Destination "/var/lib/postgresql/data"}}{{.Source}}{{end}}{{end}}' postgres | tail -n 1)"
  echo "user=$(or sql postgres "SELECT rolname FROM pg_roles WHERE rolname = 'trial'")"
  echo "databases=$(or sql postgres "SELECT datname FROM pg_database WHERE pg_get_userbyid(datdba) = 'trial' ORDER BY 1" | one_line)"
  echo "kept=$(or sql trial_app 'SELECT note FROM kept' | one_line)"
}

command=${1:-} name=${2:-} mark=${3:-}
case "$command" in
  mark) named "$name" "$mark" ;;
  drift-on | drift-off | mount-off | mount-on | backup-off | backup-on) trial "$name" "$mark" ;;
esac
case "$command" in
  facts) facts ;;
  boot) cat /proc/sys/kernel/random/boot_id ;;
  # The mark, and a row to find again after each step, made as the app's own user, as an app's tables are. Only on an
  # instance that is as the session's request makes it.
  mark)
    [ ! -e "$marked" ] || [ "$(cat "$marked")" = "$mark" ] || fail "another session marked this instance: nothing was changed"
    [ "$(or sql postgres "SELECT rolname FROM pg_roles WHERE rolname = 'trial'")" = trial ] || fail "PostgreSQL here has no user trial: nothing was changed"
    printf '%s\n' "$mark" > "$marked"
    sql trial_app "SET ROLE trial; CREATE TABLE IF NOT EXISTS kept (note text NOT NULL)" > /dev/null
    sql trial_app "SET ROLE trial; INSERT INTO kept SELECT '$mark' WHERE NOT EXISTS (SELECT 1 FROM kept)" > /dev/null
    ;;
  # The change made by hand that Check now must find: the container goes, its data stays on the volume.
  drift-on) docker rm --force postgres > /dev/null ;;
  drift-off)
    cd "$compose"
    [ ! -e postgres.pgbackrest.yml ] || fail "this instance backs up with pgBackRest: use Check and approve instead"
    docker compose --project-name postgres --file postgres.yml up --detach --wait > /dev/null 2>&1 || fail "the container didn't start"
    ;;
  # A volume that isn't there at boot: its line in fstab names a label no disk has. Nothing on the volume is touched.
  mount-off)
    grep -qxF "$real" /etc/fstab || fail "/etc/fstab doesn't have the volume's line as the console writes it"
    sed -i "s|^$real\$|$broken|" /etc/fstab
    # Detached from this SSH session, which the restart ends.
    systemd-run --quiet --on-active=2 systemctl reboot
    ;;
  # Whether Docker waited: asked of systemd alone, as any docker command would try to start it.
  mount-look)
    echo "data_mounted=$(findmnt -rn --mountpoint /srv/data > /dev/null && echo yes || echo no)"
    echo "docker=$(systemctl show --property=ActiveState --value docker.service)"
    echo "jobs=$(systemctl list-jobs --no-legend | grep -c . || true)"
    echo "under=$(find /srv/data -mindepth 1 -maxdepth 1 2> /dev/null | grep -c . || true)"
    ;;
  mount-on)
    if grep -qxF "$broken" /etc/fstab; then sed -i "s|^$broken\$|$real|" /etc/fstab; fi
    grep -qxF "$real" /etc/fstab || fail "/etc/fstab has neither line: look at it by hand"
    systemctl daemon-reload
    findmnt -rn --mountpoint /srv/data > /dev/null || mount /srv/data
    systemctl reset-failed docker.service docker.socket 2> /dev/null || true
    systemctl start docker.service
    tries=0
    until docker exec postgres pg_isready --quiet 2> /dev/null; do
      tries=$((tries + 1))
      [ "$tries" -lt 30 ] || fail "PostgreSQL didn't answer within a minute"
      sleep 2
    done
    ;;
  # A backup that must fail: the upload key is moved aside, unread, and put back.
  backup-off) if [ -e "$key" ]; then mv "$key" "$key.aside"; fi; [ -e "$key.aside" ] || fail "no pg_dump backup is set up here" ;;
  backup-on) if [ -e "$key.aside" ]; then mv "$key.aside" "$key"; fi; [ -e "$key" ] || fail "the upload key isn't there" ;;
  *) fail "unknown command" ;;
esac
