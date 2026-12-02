# Run using bin/ci

CI.run do
  step "Setup", "bin/setup --skip-server"
  # The stylesheet must build: a broken @apply would otherwise surface only in the image build.
  step "Assets: Tailwind CSS", "bin/rails tailwindcss:build"

  # In GitHub Actions, offenses also become annotations on the pull request.
  step "Style: Ruby", "bin/rubocop#{' --format progress --format github' if ENV['GITHUB_ACTIONS']}"

  step "Security: Gem audit", "bin/bundler-audit"
  step "Security: Importmap vulnerability audit", "bin/importmap audit"
  step "Security: Brakeman code analysis", "bin/brakeman --quiet --no-pager --exit-on-warn --exit-on-error"

  # Every line of app/ and lib/ must run in the suite (NFR-4). CI=1 eager-loads the app, so files
  # no spec reaches still count.
  step "Tests: RSpec", "CI=1 COVERAGE_MINIMUM=100 bundle exec rspec"
end
