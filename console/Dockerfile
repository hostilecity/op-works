# syntax=docker/dockerfile:1
# check=error=true

# The console's production image (ADR 0011). The Deploy workflow builds it on a GitHub-hosted runner,
# pushes it to the GitHub Container Registry and has Kamal (config/deploy.yml) run it on the console VM
# as two roles: web (Puma behind kamal-proxy) and worker (bin/jobs). Console CI builds it on every PR
# that touches console/. Build by hand: docker build -t console .

# Keep RUBY_VERSION in step with .ruby-version.
ARG RUBY_VERSION=3.4.13
FROM docker.io/library/ruby:$RUBY_VERSION-slim AS base

WORKDIR /rails

RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y libjemalloc2 && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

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

# A non-root user that owns only what it writes at runtime: storage/ (the worker's volume), tmp/ and
# log/. Code and gems belong to root, so a compromised process can't change what it runs. In the
# deployment the root file system is read-only and tmp/ and log/ are in-memory (config/deploy.yml).
RUN groupadd --system --gid 1000 rails && \
    useradd rails --uid 1000 --gid 1000 --create-home --shell /usr/sbin/nologin && \
    chown -R rails:rails log storage tmp && \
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
