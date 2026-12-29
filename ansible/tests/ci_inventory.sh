#!/bin/sh
# All that an instance's files can break in Ansible (Infra CI): that the inventory reads them, and the playbooks with it. Run in a
# container of Python's image, by infra-ci.yml's one job and infra-ci-full.yml's "Instance files in the inventory". Run last: it
# leaves a file that the inventory refuses.
set -eu
cd "$(dirname "$0")/.."
pip install --quiet "ansible-core==$ANSIBLE_CORE_VERSION"
commit=$(sed -n 's/^ARG COMMUNITY_DOCKER_COMMIT=//p' ../console/Dockerfile) # as ansible-lint's job does, not from Galaxy
ansible-galaxy collection install --no-deps "git+https://github.com/ansible-collections/community.docker.git,$commit"
python -m unittest tests.test_inventory
sh -eu tests/check_inventory.sh
