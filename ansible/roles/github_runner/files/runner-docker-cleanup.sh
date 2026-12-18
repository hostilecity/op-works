#!/bin/sh
# Docker's part of the clean-up after GitHub Actions jobs, run by runner-job-completed.sh (which holds the lock and
# skips a daily run while a job runs). Installed only when the instance's services include docker (RUNNER-DOCKER-OPTIONAL,
# #296): remove what jobs left in Docker, and old images and build cache; past the disk limit
# (/usr/local/lib/op-works/runner-disk-limit, the role's github_runner_disk_limit), everything unused.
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
