# Run using bin/ci, which runs all of it. Console CI runs it in parts, at once, so nobody waits for the whole suite in one
# job (CI-PARALLEL): CI_PART=checks is everything but the specs, CI_PART=2/4 a part of the specs, whose coverage
# bin/ci-specs then counts with the others'.
part = ENV["CI_PART"].presence
abort "CI_PART is checks, or a part of the specs such as 2/4" unless part.nil? || part == "checks" || part.match?(%r{\A\d+/\d+\z})
specs, checks = part != "checks", part.nil? || part == "checks"

CI.run do
  step "Setup", "bin/setup --skip-server"
  # The stylesheet must build: a broken @apply would otherwise surface only in the image build.
  step "Assets: Tailwind CSS", "bin/rails tailwindcss:build"

  # In GitHub Actions, offenses also become annotations on the pull request.
  step "Style: Ruby", "bin/rubocop#{' --format progress --format github' if ENV['GITHUB_ACTIONS']}" if checks

  step "Security: Gem audit", "bin/bundler-audit" if checks
  step "Security: Importmap vulnerability audit", "bin/importmap audit" if checks
  step "Security: Brakeman code analysis", "bin/brakeman --quiet --no-pager --exit-on-warn --exit-on-error" if checks

  # Every line of app/ and lib/ must run in the suite (NFR-4). CI=1 eager-loads the app, so files
  # no spec reaches still count.
  step "Tests: RSpec", "CI=1 COVERAGE_MINIMUM=100 bundle exec rspec" if specs && checks
  step "Tests: RSpec, part #{part}", "bin/ci-specs", "run", part if specs && !checks
end
