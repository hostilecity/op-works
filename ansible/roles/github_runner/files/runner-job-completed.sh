#!/bin/sh
# After each job (ACTIONS_RUNNER_HOOK_JOB_COMPLETED, as the runner's user), and with "daily" from
# op-works-runner-cleanup.timer (as root): remove what jobs left in Docker, and old images and build cache; past the
# disk limit (/usr/local/lib/op-works/runner-disk-limit, the role's github_runner_disk_limit), everything unused.
#
# The lock is opened read-only, so the runner's user can take it too: a job holding it only stops clean-ups (a denial
# of service, nothing more), which the docker group lets a job do anyway.
exec 9< /usr/local/lib/op-works/runner-cleanup.lock
flock -n 9 || exit 0
# The hook runs inside the finishing job; the timer must not remove a running job's containers.
if [ "${1:-}" = daily ] && pgrep -f 'bin/Runner.Worker' > /dev/null; then exit 0; fi
docker ps -aq | xargs -r docker rm -f > /dev/null 2>&1
docker volume prune -af > /dev/null 2>&1
docker network prune -f > /dev/null 2>&1
docker image prune -af --filter until=168h > /dev/null 2>&1
docker builder prune -af --filter until=72h > /dev/null 2>&1
limit=$(tr -dc 0-9 < /usr/local/lib/op-works/runner-disk-limit 2>/dev/null)
used=$(df --output=pcent / | tail -n 1 | tr -dc 0-9)
if [ "${used:-0}" -ge "${limit:-80}" ]; then
  docker image prune -af > /dev/null 2>&1
  docker builder prune -af > /dev/null 2>&1
fi
exit 0
