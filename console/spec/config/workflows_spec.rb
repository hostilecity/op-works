require "rails_helper"

# GitHub Actions (issue #50, P1-DEPLOY). CI runs on GitHub's hosted runners, free once the repository is public (owner,
# 2026-12-06): no job a pull request starts is given a secret, a deployment environment or more than read permissions,
# and none uses pull_request_target, so a fork's pull request runs there safely. Only the Deploy workflow runs on the
# homelab's trusted runner, op-works-deploy; its deploy job alone has the console environment. These examples check the
# committed workflows. A pull request can edit its own copy, so what keeps one off the trusted runner is GitHub's: a
# runner group allowing only deploy.yml on main, and approval for fork pull requests (docs/runbooks/runner-vms.md).
RSpec.describe "GitHub workflows" do
  WORKFLOWS = Rails.root.join("../.github/workflows").glob("*.yml").to_h { [ _1.basename.to_s, YAML.safe_load_file(_1, aliases: true) ] }.freeze

  # YAML reads the key "on" as true.
  def triggers(workflow)
    on = workflow.key?("on") ? workflow["on"] : workflow[true]
    (on.is_a?(Hash) ? on.keys : Array(on)).map(&:to_s)
  end

  # Only GitHub's own runner images count as hosted (review R74-12): a custom label, a runner group or an expression
  # may pick the self-hosted runner.
  HOSTED = /\A(ubuntu|windows|macos)-[0-9a-z.-]+\z/

  def hosted?(job) = job["runs-on"].is_a?(String) && job["runs-on"].match?(HOSTED)

  def self_hosted?(job) = !hosted?(job)

  DEPLOY_RUNNER = %w[self-hosted op-works-deploy].freeze

  def deploy_runner?(job) = job["runs-on"] == DEPLOY_RUNNER

  def raw(name) = Rails.root.join("../.github/workflows", name).read

  def pull_request_triggered?(workflow) = triggers(workflow).any? { _1.start_with?("pull_request") || _1 == "issue_comment" }

  # The job's own `if`, and those of the jobs it needs, as one string.
  def gates(jobs, name, seen = [])
    return "" if seen.include?(name)

    job = jobs.fetch(name)
    ([ job["if"].to_s ] + Array(job["needs"]).map { gates(jobs, _1, seen + [ name ]) }).join(" ")
  end

  it "finds the workflows" do
    expect(WORKFLOWS.keys).to include("console-ci.yml", "deploy.yml")
  end

  it "runs a pull request's jobs on GitHub's hosted runners, with no secret, no environment and read permissions" do
    WORKFLOWS.each do |name, workflow|
      next unless pull_request_triggered?(workflow)

      expect(triggers(workflow)).not_to include("pull_request_target"), name
      # In any expression, however written (secrets['X'], toJSON(secrets)), or passed on whole (R117-6).
      expect(raw(name)).not_to match(/\$\{\{[^}]*\bsecrets\b|^\s*secrets:/), "#{name} gives a pull request's code a secret"
      permissions = workflow["permissions"]
      expect(permissions == "read-all" || (permissions.is_a?(Hash) && permissions.values.all? { %w[read none].include?(_1) })).to be(true),
                                                                       "#{name}: permissions #{permissions.inspect} (R117-7)"
      workflow["jobs"].each do |job_name, job|
        expect(job["uses"]).to be_nil, "#{name}: #{job_name} calls a reusable workflow, which could pick any runner"
        expect(job["environment"]).to be_nil, "#{name}: #{job_name} uses a deployment environment and its secrets"
        expect(hosted?(job)).to be(true), "#{name}: #{job_name} runs-on #{job['runs-on'].inspect}: a pull request's code runs on GitHub's runners only"
        Array(job["permissions"]).each { |scope, level| expect(%w[read none]).to include(level), "#{name}: #{job_name}: #{scope}: #{level}" }
      end
    end
  end

  it "runs only the Deploy workflow on the homelab's runner, and CI on GitHub's" do
    WORKFLOWS.except("deploy.yml").each do |name, workflow|
      workflow["jobs"].each { |job_name, job| expect(hosted?(job)).to be(true), "#{name}: #{job_name} runs-on #{job['runs-on'].inspect}" }
    end
  end

  it "gates every self-hosted job a workflow_run starts on a push to main of this repository" do
    WORKFLOWS.each do |name, workflow|
      next unless triggers(workflow).include?("workflow_run")

      workflow["jobs"].each do |job_name, job|
        next if hosted?(job)

        expect(gates(workflow["jobs"], job_name)).to include("workflow_run.event == 'push'", "head_repository.full_name == github.repository",
                                                             "workflow_run.head_branch == 'main'"), "#{name}: #{job_name}"
      end
    end
  end

  # GitHub refuses the whole workflow file when a context is used where it isn't available, and reports that as a failed
  # run with no jobs (2026-12-06). In expressions only (R119-2), over every key that takes them before a job runs (R119-1).
  JOB_LEVEL = %w[env runs-on container services concurrency timeout-minutes strategy continue-on-error if environment].freeze
  UNAVAILABLE = /\$\{\{[^}]*\b(?:runner|steps|job|env)\./

  it "uses no context where GitHub doesn't offer it: runner, steps, job or env at job level, secrets in an if" do
    WORKFLOWS.each do |name, workflow|
      expect(workflow.slice("env", "concurrency", "run-name").to_yaml).not_to match(UNAVAILABLE), "#{name}: workflow level"
      workflow["jobs"].each do |job_name, job|
        expect(job.slice(*JOB_LEVEL).to_yaml).not_to match(UNAVAILABLE), "#{name}: #{job_name}"
        conditions = [ job["if"], *job["steps"].to_a.map { _1["if"] } ].compact.join("\n")
        expect(conditions).not_to match(/\bsecrets\b/), "#{name}: #{job_name} reads a secret in an if"
      end
    end
    expect({ "env" => { "A" => "${{ runner.temp }}/x", "B" => "runner.lan" } }.slice(*JOB_LEVEL).to_yaml).to match(UNAVAILABLE)
    expect({ "env" => { "B" => "runner.lan" } }.to_yaml).not_to match(UNAVAILABLE)
  end

  it "counts only GitHub's hosted images as hosted" do
    expect([ "ubuntu-24.04", "ubuntu-latest", "macos-15" ].map { hosted?("runs-on" => _1) }).to all(be(true))
    expect([ "self-hosted", "homelab", [ "ubuntu-24.04" ], "${{ inputs.runner }}", { "group" => "x" } ].map { hosted?("runs-on" => _1) }).to all(be(false))
  end

  it "deploys only after Console CI on main, or by hand, and on the runner only in the console environment, fetching Kamal by checksum" do
    deploy = WORKFLOWS.fetch("deploy.yml")
    expect(triggers(deploy)).to contain_exactly("workflow_run", "workflow_dispatch")
    expect((deploy["on"] || deploy[true])["workflow_run"]).to include("workflows" => [ "Console CI" ], "branches" => [ "main" ])
    expect(deploy.dig("jobs", "gate", "if")).to include("workflow_run.event == 'push'", "head_repository.full_name == github.repository")
    expect(deploy["jobs"].values).to all(satisfy { deploy_runner?(_1) }) # never the runner pull requests reach (R117-3)
    runners = deploy["jobs"].select { |_, job| job["environment"] }
    expect(runners.keys).to eq([ "deploy" ])
    expect(runners["deploy"].dig("environment", "name")).to eq("console")
    expect(runners["deploy"]["permissions"]).to eq("contents" => "read", "packages" => "read")
    expect(deploy.dig("jobs", "kamal-gems", "steps").map { _1["run"] }.compact.join).to include("bin/fetch-kamal-gems console/Gemfile.lock")
    resume = runners["deploy"]["steps"].find { _1["run"].to_s.include?("deploy-pause resume") }
    expect(resume["if"]).to eq("failure() || cancelled()")
  end

  # Console CI's container jobs run as root and share RUNNER_TEMP with Deploy's host jobs (a root-owned kamal-gems
  # directory there broke Install Kamal on the runner, 2026-12-07).
  it "keeps every root-run container job out of RUNNER_TEMP, and installs Kamal into a directory of the deploy's own" do
    WORKFLOWS.each do |name, workflow|
      workflow["jobs"].each do |id, job|
        next unless job["container"]

        expect(job["steps"].map { _1["run"].to_s }.join).not_to match(/\$RUNNER_TEMP|\$\{\{\s*runner\.temp/), "#{name} #{id} runs as root"
      end
    end
    install = WORKFLOWS.fetch("deploy.yml").dig("jobs", "deploy", "steps").find { _1["name"] == "Install Kamal" }
    expect(install["run"]).to include('mktemp -d "$RUNNER_TEMP/')
  end

  # kamal deploy never starts accessories (P3-BUILD): Deploy starts the preseed server when it isn't up on IMAGE_BUILD_HTTP.
  it "starts the image build's preseed server from Deploy, leaving a running one alone" do
    run = WORKFLOWS.fetch("deploy.yml").dig("jobs", "deploy", "steps").find { _1["name"] == "Deploy with Kamal" }["run"]
    expect(run).to include('grep -qF "$IMAGE_BUILD_HTTP->8080/tcp"', "kamal accessory reboot preseed")
    expect(run).not_to include("kamal accessory boot") # it skips a stopped container, or one on an old address (R147-1)
    expect(run.index("kamal deploy")).to be < run.index("kamal accessory reboot")
  end

  # Owner, 2026-12-15: a pull request whose only watched changes are instance files (the console opens these, and their
  # apply waits for this check) runs just the specs that check the committed files; anything else bin/ci watches, and
  # every push to main, runs it all. "Console CI" reports either way, for branch protection and the console.
  INSTANCE_SPECS = %w[spec/services/generated/services_file_spec.rb spec/services/generated/instance_file_spec.rb].freeze

  it "checks an instance-files-only pull request with their specs alone, and anything else with bin/ci" do
    workflow = WORKFLOWS.fetch("console-ci.yml")
    jobs = workflow["jobs"]
    filters = YAML.safe_load(jobs.dig("changes", "steps").find { _1["id"] == "filter" }.dig("with", "filters"))
    expect(filters.keys).to eq(%w[console services])
    expect(filters["console"]).to include("console/**", "ansible/roles/*/meta/console.yml", "ansible/requirements.yml", ".github/workflows/**")
    expect(filters["console"].grep(/instance_/)).to be_empty
    # Every committed instance and services file, in any root (legacy tenants' projects/ and new tenants' tenants/), is
    # watched, and so is a new tenant's.
    repo = Rails.root.join("..")
    watched = ->(file) { filters["services"].any? { File.fnmatch?(_1, file, File::FNM_PATHNAME) } }
    files = repo.glob("tf-config/{projects,tenants}/*/instance_*.{tf,services.yml}").map { _1.relative_path_from(repo).to_s }
    expect(files).to include(a_string_starting_with("tf-config/projects/"), a_string_starting_with("tf-config/tenants/"))
    files.each { |file| expect(watched.(file)).to be(true), file }
    %w[instance_web.tf instance_web.services.yml].each { expect(watched.("tf-config/tenants/new-tenant/#{_1}")).to be(true), _1 }
    expect(watched.("tf-config/projects/fleet/main.tf")).to be(false)

    # Only the job that lists the pull request's files may read pull requests.
    expect(workflow["permissions"]).to eq("contents" => "read")
    expect(jobs.select { |_, job| job["permissions"] }.transform_values { _1["permissions"] })
      .to eq("changes" => { "contents" => "read", "pull-requests" => "read" })

    outputs = jobs.dig("changes", "outputs")
    expect(outputs["console"]).to eq("${{ github.event_name == 'push' && 'true' || steps.filter.outputs.console }}") # a push to main runs it all
    expect(outputs["services_only"])
      .to eq("${{ github.event_name == 'pull_request' && steps.filter.outputs.console != 'true' && steps.filter.outputs.services == 'true' }}")
    expect(jobs.slice("test", "image").values.map { _1["if"] }).to all(eq("needs.changes.outputs.console == 'true'"))

    services = jobs.fetch("services")
    expect(services["if"]).to eq("needs.changes.outputs.services_only == 'true'")
    expect(services["container"]).to eq(jobs.dig("test", "container")) # the same Ruby
    expect(services["services"]).to eq(jobs.dig("test", "services")) # the specs boot the app, which needs the database
    expect(services["env"]).to eq(jobs.dig("test", "env"))
    expect(services["steps"].first).to include("with" => { "persist-credentials" => false })
    expect(services["steps"].last["run"]).to eq("bundle exec rspec #{INSTANCE_SPECS.join(' ')}")
    expect(Rails.root.join(INSTANCE_SPECS[0]).read).to include('repo.glob("tf-config/{projects,tenants}/*/instance_*.services.yml")')
    expect(Rails.root.join(INSTANCE_SPECS[1]).read).to include('repo.glob("tf-config/{projects,tenants}/*/instance_*.tf")')

    result = jobs.fetch("result")
    expect(result.values_at("name", "if")).to eq([ "Console CI", "always()" ])
    expect(result["needs"]).to match_array(jobs.keys - [ "result" ])
    expect(result["steps"].first["if"]).to include(*(jobs.keys - [ "result" ]).map { "needs.#{_1}.result != 'success'" })
  end

  it "pins every action to a commit" do
    WORKFLOWS.each do |name, workflow|
      workflow["jobs"].each_value do |job|
        Array(job["steps"]).filter_map { _1["uses"] }.each do |action|
          expect(action).to match(/@[0-9a-f]{40}\z/), "#{name} uses #{action} without a pinned commit"
        end
      end
    end
  end

  it "gives secrets only to the steps that need them, never the deploy job's whole environment" do
    env = WORKFLOWS.fetch("deploy.yml").dig("jobs", "deploy", "env")
    expect(env.values.grep(/secrets\./)).to be_empty
  end
end
