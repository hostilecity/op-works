# syntax=docker/dockerfile:1
# check=error=true

# The console's production image (ADR 0011). The Deploy workflow builds it on a GitHub-hosted runner,
# pushes it to the GitHub Container Registry and has Kamal (config/deploy.yml) run it on the console VM
# as two roles: web (Puma behind kamal-proxy) and worker (bin/jobs). Console CI builds it on every PR
# that touches console/. Build by hand: docker build -t console .

# Keep RUBY_VERSION in step with .ruby-version.
ARG RUBY_VERSION=3.4.13
# Console CI passes mirror.gcr.io (Google's Docker Hub mirror); Deploy builds from Docker Hub.
ARG BASE_REGISTRY=docker.io
FROM ${BASE_REGISTRY}/library/ruby:$RUBY_VERSION-slim AS base

WORKDIR /rails

RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y libjemalloc2 && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

# The worker's tools (P1-RUNS, ADR 0003): Terraform and Packer at pinned versions from HashiCorp's signed apt repository,
# Ansible in its own virtualenv by hash, and age (ADR 0018) and gpgv (UBI-TEMPLATE) at trixie's version, unpinned like the base packages. Both
# roles share the image; only the worker runs them. A version change is a reviewed edit here (and in
# config/ansible-requirements.txt).
#   - The Ansible collections ansible/requirements.yml pins come from their GitHub repositories at the exact commit of
#     the release tag, checked here, so neither Galaxy nor a moved tag changes what is installed. community.docker's one
#     dependency is used only by its inventory plugins, which the playbooks don't use, so it isn't installed.
#   - The HashiCorp keyring must hold exactly one key, whose primary fingerprint is the one HashiCorp published after the
#     10 September 2026 rotation; any other or extra key stops the build (review R71-7).
#   - That repository is trusted for terraform and packer only (apt preferences), never for another package name.
#   - Ansible and every Python package it needs are installed by hash.
ARG TERRAFORM_VERSION=1.17.3
ARG PACKER_VERSION=1.16.3
ARG HASHICORP_FINGERPRINT=D55C0D1AC78A8D8126CB631CFC9CA96ACA026560
ARG COMMUNITY_DOCKER_VERSION=5.4.1
ARG COMMUNITY_DOCKER_COMMIT=0d98c821a838b721716fb5de47096df11a92534c
COPY config/ansible-requirements.txt /tmp/ansible-requirements.txt
RUN set -eux; \
    . /etc/os-release; test "$VERSION_CODENAME" = trixie; \
    apt-get update -qq; \
    apt-get install --no-install-recommends -y ca-certificates curl git gnupg openssh-client python3-venv; \
    curl -fsSL -o /tmp/hashicorp.asc https://apt.releases.hashicorp.com/gpg; \
    gpg --dearmor -o /usr/share/keyrings/hashicorp.gpg /tmp/hashicorp.asc; \
    keys="$(gpg --show-keys --with-colons /usr/share/keyrings/hashicorp.gpg)"; \
    test "$(printf '%s\n' "$keys" | grep -c '^pub:')" = 1; \
    test "$(printf '%s\n' "$keys" | awk -F: '$1 == "pub" { want = 1; next } want && $1 == "fpr" { print $10; exit }')" = "$HASHICORP_FINGERPRINT"; \
    echo "deb [signed-by=/usr/share/keyrings/hashicorp.gpg] https://apt.releases.hashicorp.com trixie main" > /etc/apt/sources.list.d/hashicorp.list; \
    printf 'Package: *\nPin: origin apt.releases.hashicorp.com\nPin-Priority: -1\n\nPackage: terraform packer\nPin: origin apt.releases.hashicorp.com\nPin-Priority: 500\n' > /etc/apt/preferences.d/hashicorp; \
    apt-get update -qq; \
    apt-get install --no-install-recommends -y "terraform=${TERRAFORM_VERSION}-*" "packer=${PACKER_VERSION}-*"; \
    apt-get install --no-install-recommends -y age gpgv; \
    python3 -m venv /opt/ansible; \
    /opt/ansible/bin/pip install --no-cache-dir --require-hashes --only-binary=:all: -r /tmp/ansible-requirements.txt; \
    ln -s /opt/ansible/bin/ansible /opt/ansible/bin/ansible-playbook /opt/ansible/bin/ansible-inventory /opt/ansible/bin/ansible-galaxy /opt/ansible/bin/ansible-doc /usr/local/bin/; \
    git clone --quiet --depth 1 --branch "$COMMUNITY_DOCKER_VERSION" https://github.com/ansible-collections/community.docker /tmp/community.docker; \
    test "$(git -C /tmp/community.docker rev-parse HEAD)" = "$COMMUNITY_DOCKER_COMMIT"; \
    HOME=/tmp ansible-galaxy collection install --no-deps -p /opt/ansible/collections /tmp/community.docker; \
    rm -rf /tmp/community.docker /tmp/.ansible; \
    apt-get purge -y gnupg curl; apt-get autoremove -y; \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives /tmp/hashicorp.asc /tmp/ansible-requirements.txt; \
    terraform version | grep -q "Terraform v${TERRAFORM_VERSION}"; packer version | grep -q "v${PACKER_VERSION}"; \
    age --version; age-keygen --version; gpgv --version > /dev/null; HOME=/tmp ansible --version | grep -q "core 2.22.1"; \
    HOME=/tmp ANSIBLE_COLLECTIONS_PATH=/opt/ansible/collections ansible-doc -t module community.docker.docker_network_info > /dev/null

# The bootsnap cache lives outside tmp/, which the deployment mounts as an in-memory tmpfs: precompiled here, read-only
# at runtime, so containers don't recompile at boot or spend the tmpfs and memory limit on it.
ENV RAILS_ENV="production" \
    BOOTSNAP_CACHE_DIR="/rails/vendor/bootsnap" \
    BUNDLE_DEPLOYMENT="1" \
    BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_WITHOUT="development:test"

# Throw-away build stage to keep compilers out of the final image.
FROM base AS build

RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y build-essential git libpq-dev libyaml-dev pkg-config && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

COPY Gemfile Gemfile.lock ./
RUN bundle install && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache "${BUNDLE_PATH}"/ruby/*/bundler/gems/*/.git && \
    bundle exec bootsnap precompile --gemfile

COPY . .

RUN bundle exec bootsnap precompile app/ lib/

# Assets need a secret key base to boot, not a real one.
RUN SECRET_KEY_BASE_DUMMY=1 ./bin/rails assets:precompile

# Final stage.
FROM base

COPY --from=build "${BUNDLE_PATH}" "${BUNDLE_PATH}"
COPY --from=build /rails /rails

# A non-root user that owns only what it writes at runtime: storage/ (the worker's volume), preseed/ (the image build's
# preseeds, a volume the preseed accessory serves, P3-BUILD), tmp/ and log/. Code and gems belong to root, so a compromised process can't change what it runs. In the
# deployment the root file system is read-only and tmp/ and log/ are in-memory (config/deploy.yml).
RUN groupadd --system --gid 1000 rails && \
    useradd rails --uid 1000 --gid 1000 --create-home --shell /usr/sbin/nologin && \
    mkdir -p preseed && chown -R rails:rails log storage tmp preseed && \
    chmod 755 "${BUNDLE_PATH}"
USER 1000:1000
ENV BOOTSNAP_READONLY="1"

# Prepares the database before Puma starts; the worker command (bin/jobs) runs without it.
ENTRYPOINT ["/rails/bin/docker-entrypoint"]

# Plain HTTP on 3000, where kamal-proxy sends requests and checks /up. It terminates TLS in front, so
# 3000 is never published.
ENV PORT="3000"
EXPOSE 3000
CMD ["bundle", "exec", "puma", "-C", "config/puma.rb"]
