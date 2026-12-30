require "rails_helper"

# GitHub Actions (issue #50, P1-DEPLOY). CI runs on GitHub's hosted runners, free once the repository is public (owner,
# 2026-12-06): no job a pull request starts is given a secret, a deployment environment or more than read permissions,
# and none uses pull_request_target, so a fork's pull request runs there safely. Only the Deploy workflow runs on the
# homelab's trusted runner, op-works-deploy; its deploy job alone has the console environment. These examples check the
# committed workflows. A pull request can edit its own copy, so what keeps one off the trusted runner is GitHub's: a
# runner group allowing only deploy.yml on main, and approval for fork pull requests (docs/runbooks/runner-vms.md).
RSpec.describe "GitHub workflows" do
  WORKFLOWS = Rails.root.join("../.github/workflows").glob("*.yml").to_h { [ _1.basename.to_s, YAML.safe_load_file(_1, aliases: true) ] }.freeze

  # The steps that more than one job has, each in a file of its own.
  ACTIONS = Rails.root.join("../.github/actions").glob("*/action.yml").to_h { [ _1.dirname.basename.to_s, YAML.safe_load_file(_1) ] }.freeze

  # A job's steps, with those of the repository's own actions in their place.
  def steps_of(job) = Array(job["steps"]).flat_map { |step| (own = step["uses"].to_s[%r{\A\./\.github/actions/([a-z-]+)\z}, 1]) ? ACTIONS.fetch(own).dig("runs", "steps") : [ step ] }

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
    expect(WORKFLOWS.keys).to include("console-ci.yml", "console-ci-full.yml", "infra-ci.yml", "infra-ci-full.yml", "deploy.yml")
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

  # The wait for a run is a step of its own before Kamal takes its lock (a cancel in Kamal's hook would leave it held);
  # whichever step fails or is cancelled, runs are resumed and this run's lock released.
  it "waits for runs before Kamal, fits the wait and the longest stop in the job's time, and cleans up after either" do
    job = WORKFLOWS.fetch("deploy.yml").dig("jobs", "deploy")
    steps = job["steps"]
    at = ->(text) { steps.index { _1["run"].to_s.include?(text) } }
    pause = steps[at.("bin/deploy-pause pause")]
    kamal = steps[at.("kamal deploy --skip-push")]
    expect([ at.("bin/deploy-pause pause"), at.("kamal deploy --skip-push"), at.("bin/deploy-pause resume"), at.("bin/deploy-unlock") ]).to eq([ 0, 1, 2, 3 ].map { _1 + at.("bin/deploy-pause pause") })
    expect(pause["env"]).to include("DEPLOY_PAUSE_WAIT" => "1800", "KAMAL_VERSION" => "${{ needs.gate.outputs.sha }}", "DEPLOY_SKIP_PAUSE" => kamal["env"]["DEPLOY_SKIP_PAUSE"])
    expect(steps.select { _1.dig("env", "DEPLOY_PAUSE_WAIT") }).to eq([ pause ]) # the hook asks once
    expect(job["env"]).not_to include("DEPLOY_PAUSE_WAIT")
    %w[bin/deploy-pause\ resume bin/deploy-unlock].each { expect(steps[at.(_1)]["if"]).to eq("failure() || cancelled()") }

    expect(kamal["env"]).to include("GIT_CONFIG_COUNT" => "1", "GIT_CONFIG_KEY_0" => "user.name", "GIT_CONFIG_VALUE_0" => "Deploy run ${{ github.run_id }}-${{ github.run_attempt }}")
    expect(steps[at.("bin/deploy-unlock")]["run"]).to include('bin/deploy-unlock "Deploy run $GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"')

    expect(pause["run"]).to eq("exec bin/deploy-pause pause") # so a cancel reaches it, not only the step's shell
    expect(kamal["run"].scan(/^ *([^#\n]*)\bkamal (?:deploy|accessory reboot)\b/).flatten).to eq([ "stoppable ", "stoppable " ])

    longest_stop = Integer(steps.find { _1["name"] == "Check the deploy settings" }["run"][/"\$WORKER_STOP_TIMEOUT" -le (\d+)/, 1])
    expect(job["timeout-minutes"] * 60).to be >= longest_stop + Integer(pause["env"]["DEPLOY_PAUSE_WAIT"]) + 15 * 60
  end

  # GitHub signals only the step's shell on a cancel, then goes on to the clean-up once it ends.
  it "stops Kamal when its step is cancelled, and ends only once Kamal has" do
    script = WORKFLOWS.fetch("deploy.yml").dig("jobs", "deploy", "steps").find { _1["name"] == "Deploy with Kamal" }["run"]
    env = %w[SECRET_KEY_BASE DATABASE_PASSWORD CREDENTIALS_PRIVATE_KEY DEPLOY_SHA].index_with("x").merge("IMAGE" => "o/i", "DEPLOY_TOKEN" => "x" * 40, "IMAGE_BUILD_HTTP" => "")
    Dir.mktmpdir do |dir|
      File.write("#{dir}/step", script)
      # Takes a moment to stop, as Kamal does.
      File.write("#{dir}/kamal", %(#!/usr/bin/env ruby\nexit if ARGV.first == 'server'\nbegin\n  File.write("#{dir}/started", "")\n  sleep 60\nensure\n  sleep 0.5\n  File.write("#{dir}/stopped", "")\nend\n))
      File.chmod(0o755, "#{dir}/kamal")
      %w[INT TERM].each do |signal|
        FileUtils.rm_f([ "#{dir}/started", "#{dir}/stopped" ])
        shell = Process.spawn(env.merge("PATH" => "#{dir}:#{ENV.fetch('PATH')}"), "bash", "--noprofile", "--norc", "-eo", "pipefail", "#{dir}/step", %i[out err] => "#{dir}/out")
        Timeout.timeout(10) { sleep 0.05 until File.exist?("#{dir}/started") }
        Process.kill(signal, shell)
        Timeout.timeout(10) { Process.wait(shell) }
        expect($?.exitstatus).to eq(130), File.read("#{dir}/out")
        expect(File).to exist("#{dir}/stopped")
      end
      File.write("#{dir}/kamal", "#!/bin/sh\nexit 3\n")
      expect(system(env.merge("PATH" => "#{dir}:#{ENV.fetch('PATH')}"), "bash", "-eo", "pipefail", "#{dir}/step")).to be(false) # a failed deploy still fails
    end
  end

  # Kamal won't deploy to a kamal-proxy older than it needs, and its reboot stops the old one before it starts the new. The
  # stand-in keeps the container as Docker does: its version, and whether it runs.
  it "replaces an older kamal-proxy before it deploys, running or stopped, and leaves a current, newer or missing one alone" do
    script = WORKFLOWS.fetch("deploy.yml").dig("jobs", "deploy", "steps").find { _1["name"] == "Deploy with Kamal" }["run"]
    env = %w[SECRET_KEY_BASE DATABASE_PASSWORD CREDENTIALS_PRIVATE_KEY].index_with("x").merge("DEPLOY_SHA" => "abc", "IMAGE" => "o/i", "DEPLOY_TOKEN" => "x" * 40, "IMAGE_BUILD_HTTP" => "")
    wanted = Rails.root.join("config/deploy.yml").read[/^    version: (v[\d.]+)$/, 1]
    Dir.mktmpdir do |dir|
      File.write("#{dir}/kamal", <<~SH)
        #!/bin/sh
        cd "#{dir}"; echo "$*" >> calls
        [ -f fails ] && case "$*" in "$(cat fails)"*) exit 1 ;; esac
        case "$*" in
          "server exec docker inspect kamal-proxy --format '{{.Config.Image}}'")
            echo "Running '$*' on console.lan..."
            [ -f version ] || { echo "Error: No such object: kamal-proxy" >&2; exit 1; }
            echo "App Host: console.lan"; echo "basecamp/kamal-proxy:$(cat version)" ;;
          "server exec docker pull"*) ;;
          "proxy reboot --confirmed") echo stopped > state; [ -f cut ] && exit 1; echo "#{wanted}" > version; echo running > state ;;
          "deploy "*)
            [ -f version ] && [ "$(printf '%s\\n' "$(cat version)" "#{wanted}" | sort -V | head -1)" != "#{wanted}" ] && { echo "kamal-proxy version $(cat version) is too old" >&2; exit 1; }
            [ -f version ] || echo "#{wanted}" > version; echo running > state ;;
        esac
      SH
      File.chmod(0o755, "#{dir}/kamal")
      deploy = lambda do |**left|
        FileUtils.rm_f(%w[calls fails cut].map { "#{dir}/#{_1}" })
        left.each { |name, value| value ? File.write("#{dir}/#{name}", value) : FileUtils.rm_f("#{dir}/#{name}") }
        passed = system(env.merge("PATH" => "#{dir}:#{ENV.fetch('PATH')}"), "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script, chdir: Rails.root.to_s, %i[out err] => File::NULL)
        [ passed, File.readlines("#{dir}/calls", chomp: true).drop(1).map { _1.split.first(2).join(" ") }, *%w[version state].map { |name| File.exist?("#{dir}/#{name}") ? File.read("#{dir}/#{name}").chomp : nil } ]
      end
      replaced = [ true, [ "server exec", "proxy reboot", "deploy --skip-push" ], wanted, "running" ]
      expect(deploy.(version: "v0.9.2", state: "running")).to eq(replaced)
      expect(File.read("#{dir}/calls")).to include("server exec docker pull basecamp/kamal-proxy:#{wanted}\n")
      expect(deploy.(version: "v0.9.2", state: "stopped")).to eq(replaced)
      expect(deploy.(version: wanted, state: "running")).to eq([ true, [ "deploy --skip-push" ], wanted, "running" ])
      expect(deploy.(version: "v0.99.0", state: "running")).to eq([ true, [ "deploy --skip-push" ], "v0.99.0", "running" ])
      expect(deploy.(version: nil, state: nil)).to eq([ true, [ "deploy --skip-push" ], wanted, "running" ]) # a new host, or docker rm -f

      expect(deploy.(version: "v0.9.2", state: "running", fails: "server exec docker pull")).to eq([ false, [ "server exec" ], "v0.9.2", "running" ])
      # Cut off after its stop: down, and the next deploy puts it right.
      expect(deploy.(version: "v0.9.2", state: "running", cut: "1")).to eq([ false, [ "server exec", "proxy reboot" ], "v0.9.2", "stopped" ])
      expect(deploy.()).to eq(replaced)
    end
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

  # Whether GitHub would run a step or job with this `if`, given each needed job's result and outputs.
  def condition(text, needs)
    ruby = text.gsub(/contains\(needs\.\*\.result, '(\w+)'\)/) { needs.values.any? { |job| job[:result] == $1 }.to_s }
               .gsub(/needs\.(\w+)\.result/) { needs.fetch($1.to_sym)[:result].inspect }
               .gsub(/needs\.(\w+)\.outputs\.(\w+)/) { needs.fetch($1.to_sym).fetch(:outputs, {}).fetch($2.to_sym, "").inspect }
    expect(ruby).to match(/\A(?:"[^"]*"|'[^']*'|true|false|==|!=|&&|\|\||[()\s])+\z/), ruby
    eval(ruby) # rubocop:disable Security/Eval -- only literals and operators, checked above
  end

  # Owner, 2026-12-22 (and 2026-12-15, for instance files on pull requests): a Terraform or Ansible change doesn't run the
  # console's suite, on a pull request or on main. console/bin/ci-scope decides (spec/bin/ci_scope_spec.rb); "Console CI"
  # reports either way, for branch protection, the console and Deploy.
  it "decides both CI workflows' jobs with bin/ci-scope, on every event, reading only the repository and its runs" do
    { "console-ci-full.yml" => %w[console specs], "infra-ci-full.yml" => %w[terraform packer inventory ansible real] }.each do |name, outputs|
      workflow = WORKFLOWS.fetch(name)
      expect(triggers(workflow)).to contain_exactly("pull_request", "push")
      changes = workflow.dig("jobs", "changes")
      expect(changes).not_to include("if", "continue-on-error")
      expect(changes["outputs"]).to eq(outputs.to_h { [ _1, "${{ steps.scope.outputs.#{_1} }}" ] })
      expect(workflow["permissions"]).to eq("contents" => "read")
      expect(workflow["jobs"].select { |_, job| job["permissions"] }.transform_values { _1["permissions"] })
        .to eq("changes" => { "contents" => "read", "actions" => "read" })
      checkout, scope = changes["steps"]
      expect(changes["steps"].size).to eq(2)
      expect(checkout["with"]).to include("persist-credentials" => false, "fetch-depth" => "${{ github.event_name == 'pull_request' && 2 || 1000 }}")
      expect(checkout["with"]).not_to include("ref", "repository")
      expect(scope).to include("id" => "scope", "run" => "ruby console/bin/ci-scope #{name}", "env" => { "GH_TOKEN" => "${{ github.token }}" })
      expect(scope).not_to include("if", "continue-on-error")
    end
  end

  it "is green for Infra CI only when each job it needed passed" do
    jobs = WORKFLOWS.dig("infra-ci-full.yml", "jobs")
    checks = %w[terraform packer inventory ansible real]
    needing = checks.index_with { [ _1 ] }.merge("terraform" => %w[terraform providers], "packer" => %w[packer harden], "real" => %w[volumes first_check postgres reboot]) # each output's jobs
    expect(jobs.keys).to match_array(%w[changes wording result] + needing.values.flatten)
    needing.each { |output, names| names.each { expect(jobs.dig(_1, "if")).to eq("needs.changes.outputs.#{output} == 'true'") } }
    expect(jobs["wording"]).not_to include("if", "needs")
    expect(jobs.values.flat_map { [ _1, *_1["steps"] ] }.select { _1.key?("continue-on-error") }).to be_empty
    result = jobs.fetch("result")
    expect(result.values_at("name", "if")).to eq([ "Infra CI", "always()" ])
    expect(result["needs"]).to match_array(jobs.keys - [ "result" ])
    expect(result["steps"].first["run"]).to eq("exit 1")
    fails = lambda do |needed: {}, **results|
      needs = (%i[changes wording] + needing.values.flatten.map(&:to_sym)).to_h { |job| [ job, { result: results.fetch(job, %i[changes wording].include?(job) ? "success" : "skipped") } ] }
      needs[:changes][:outputs] = checks.to_h { [ _1.to_sym, "false" ] }.merge(needed)
      condition(result["steps"].first["if"], needs)
    end
    expect(fails.()).to be(false) # nothing it checks changed
    expect(fails.(needed: checks.to_h { [ _1.to_sym, "true" ] }, terraform: "success", providers: "success", packer: "success", harden: "success", inventory: "success", ansible: "success", volumes: "success", first_check: "success", postgres: "success", reboot: "success")).to be(false)
    needing.each do |output, names|
      passed = names.to_h { [ _1.to_sym, "success" ] }
      expect(fails.(needed: { output.to_sym => "true" }, **passed)).to be(false), output
      expect(fails.(needed: { output.to_sym => "" })).to be(true), output # no answer isn't "not needed"
      passed.each_key do |job|
        %w[failure cancelled skipped].each { |bad| expect(fails.(needed: { output.to_sym => "true" }, **passed, job => bad)).to be(true), "#{job} #{bad}" }
        %w[failure cancelled].each { |bad| expect(fails.(job => bad)).to be(true), "#{job} #{bad}" }
      end
    end
    %i[changes wording].product(%w[failure cancelled skipped]).each { |job, bad| expect(fails.(job => bad)).to be(true), "#{job} #{bad}" }
  end

  it "runs the full suite, or else the specs of the files that changed, and is green only when what was needed passed" do
    jobs = WORKFLOWS.dig("console-ci-full.yml", "jobs")
    expect(jobs.keys).to contain_exactly("changes", "checks", "specs", "test", "services", "image", "result")
    expect(jobs.slice("checks", "specs", "test", "image").values.map { _1["if"] }).to all(eq("needs.changes.outputs.console == 'true'"))

    services = jobs.fetch("services")
    expect(services["if"]).to eq("needs.changes.outputs.console == 'false' && needs.changes.outputs.specs != ''")
    expect(jobs.slice("checks", "specs", "test").values.map { _1["container"] }).to all(eq(services["container"])) # the same Ruby
    expect(services["services"]).to eq(jobs.dig("specs", "services")) # the specs boot the app, which needs the database
    # The same specs run in either job, so both install the same tools. Chromium is for system specs, which run only in the full suite.
    tools = ->(job) { job["steps"].filter_map { _1["run"].to_s[/apt-get install --no-install-recommends -y (.+)$/, 1] }.flat_map(&:split) }
    expect(tools.(jobs.fetch("specs"))).to eq(%w[age chromium gpgv])
    expect(tools.("steps" => steps_of(services))).to eq(%w[age gpgv])
    expect(services["env"]).to eq(jobs.dig("specs", "env"))
    expect(services["steps"].first).to include("with" => { "persist-credentials" => false })
    expect(services["steps"].last).to include("uses" => "./.github/actions/instance-specs", "with" => { "specs" => "${{ needs.changes.outputs.specs }}" })
    specs = ACTIONS.fetch("instance-specs").dig("runs", "steps")
    expect(specs.last).to include("run" => "bundle exec rspec $SPECS", "env" => { "SPECS" => "${{ inputs.specs }}" })
    expect(jobs.values.flat_map { [ _1, *_1["steps"] ] }.select { _1.key?("continue-on-error") }).to be_empty
    # Its gems: any run may take main's, for its own lockfile and nothing near it, and only main's runs may leave some.
    take, keep = %w[restore save].map { |what| specs.find { _1["uses"].to_s.start_with?("actions/cache/#{what}@") } }
    expect(take["with"].keys).to eq(%w[path key])
    expect(take.dig("with", "key")).to include("hashFiles('console/.ruby-version', 'console/Gemfile.lock')")
    expect(take.dig("with", "key")).to include("-debian-${{ steps.image.outputs.debian }}-")
    expect(specs.find { _1["id"] == "image" }["run"]).to eq('echo "debian=$(cat /etc/debian_version)" >> "$GITHUB_OUTPUT"')
    expect(keep.dig("with", "key")).to eq("${{ steps.gems.outputs.cache-primary-key }}")
    expect(keep["if"]).to start_with("github.event_name == 'push' && ")
    every = WORKFLOWS.values.flat_map { _1["jobs"].values }.flat_map { Array(_1["steps"]) } + ACTIONS.values.flat_map { _1.dig("runs", "steps") }
    expect(every.count { _1["uses"].to_s.start_with?("actions/cache") }).to eq(2)

    result = jobs.fetch("result")
    expect(result.values_at("name", "if")).to eq([ "Console CI", "always()" ])
    expect(result["needs"]).to match_array(jobs.keys - [ "result" ])
    fails = lambda do |changes: "success", console: "false", specs: "", checks: "skipped", parts: "skipped", test: "skipped", image: "skipped", services: "skipped"|
      condition(result["steps"].first["if"], changes: { result: changes, outputs: { console:, specs: } }, checks: { result: checks }, specs: { result: parts }, test: { result: test }, image: { result: image },
                                             services: { result: services })
    end
    expect(result["steps"].first["run"]).to eq("exit 1")
    expect(fails.()).to be(false) # nothing watched changed
    full = { console: "true", checks: "success", parts: "success", test: "success", image: "success" }
    expect(fails.(**full)).to be(false)
    expect(fails.(specs: "spec/a_spec.rb", services: "success")).to be(false)
    %w[failure cancelled skipped].each do |bad|
      expect(fails.(changes: bad)).to be(true), bad
      %i[checks parts test image].each { |job| expect(fails.(**full, job => bad)).to be(true), "#{job} #{bad}" }
      expect(fails.(specs: "spec/a_spec.rb", services: bad)).to be(true), bad
    end
    expect(fails.(console: "")).to be(true) # no answer isn't "not needed"
    %w[failure cancelled].each { |bad| expect(fails.(services: bad)).to be(true), bad }
  end

  # CI-ONE-JOB (owner, 2026-12-29): his changes waited for a runner three times over.
  describe "for a pull request of what the console generates alone" do
    let(:pairs) { { "console-ci.yml" => "console-ci-full.yml", "infra-ci.yml" => "infra-ci-full.yml" } }

    def on(workflow) = workflow["on"] || workflow[true]

    def job(name) = WORKFLOWS.dig(name, "jobs", "result")

    # What a step's `if` comes to, given what the steps before it said.
    def step_condition(text, outputs, **outcomes)
      ruby = text.gsub(/steps\.scope\.outputs\.(\w+)/) { outputs.fetch($1.to_sym, "").inspect }.gsub(/steps\.(\w+)\.outcome/) { outcomes.fetch($1.to_sym, "skipped").inspect }
      expect(ruby).to match(/\A(?:"[^"]*"|'[^']*'|!|==|!=|&&|\|\||[()\s])+\z/), ruby
      eval(ruby) # rubocop:disable Security/Eval -- only literals and operators, checked above
    end

    it "is one job, which is the required check itself, in the file whose runs the console reads" do
      expect(pairs.keys).to match_array(Integrations::Github::REQUIRED.values)
      Integrations::Github::REQUIRED.each do |check, file|
        workflow = WORKFLOWS.fetch(file)
        expect(workflow["jobs"].keys).to eq(%w[result])
        expect(job(file)).not_to include("if", "needs", "strategy", "continue-on-error")
        expect([ job(file)["name"], WORKFLOWS.dig(pairs[file], "jobs", "result", "name"), WORKFLOWS.dig(pairs[file], "name") ]).to eq([ check ] * 3)
        expect(workflow["name"]).not_to eq(check) # Deploy goes by the full workflow's name
        expect(job(file)["steps"].select { _1.key?("continue-on-error") }).to be_empty
        expect(job(file)["permissions"]).to eq("contents" => "read", "actions" => "read")
        expect(workflow.dig("concurrency", "group")).not_to eq(WORKFLOWS.dig(pairs[file], "concurrency", "group"))
      end
    end

    let(:lists) do
      script = 'load ARGV[0]; puts JSON.generate([ CiScope::STARTS, CiScope::GENERATED ])'
      JSON.parse(Open3.capture2(RbConfig.ruby, "-rjson", "-e", script, Rails.root.join("bin/ci-scope").to_s).first)
    end

    # As GitHub matches a file to a workflow's paths.
    def listed?(globs, file) = globs.any? { File.fnmatch?(_1.sub(%r{/\*\*\z}, "/**/*"), file, File::FNM_PATHNAME | File::FNM_DOTMATCH) }

    # The workflows that GitHub starts for a pull request that changes these files.
    def started(files)
      WORKFLOWS.slice(*pairs.to_a.flatten).select do |_, workflow|
        only, ignored = on(workflow)["pull_request"].values_at("paths", "paths-ignore")
        only ? files.any? { listed?(only, _1) } : files.any? { !listed?(ignored, _1) }
      end.keys
    end

    it "is told from any other by its files alone, by the same lists everywhere, and leaves none without a workflow" do
      starts, generated = lists
      expect(starts.map { _1.delete_suffix("/**") } + generated).to all(match(/\A[^{}\[\]?+!]+\z/)) # which GitHub reads otherwise, or not at all
      expect(generated.reject { listed?(starts, _1.gsub("*", "x")) }).to be_empty
      pairs.each do |file, full|
        expect(on(WORKFLOWS[file])).to eq("pull_request" => { "paths" => starts })
        expect(on(WORKFLOWS[full])).to eq("pull_request" => { "paths-ignore" => generated }, "push" => { "branches" => [ "main" ] })
        expect(job(file)["steps"].find { _1["id"] == "scope" }["run"]).to end_with("ruby console/bin/ci-scope #{file}\n").or(eq("ruby console/bin/ci-scope #{file}"))
      end
    end

    # What each kind of change has in its files, all it can. A change writes some of its kind's, and a revert of its pull request
    # changes the same ones, so each file has to start them by itself. nil: a kind that opens no pull request.
    FILES = lambda do |own, from|
      path = ->(root, file) { { "delete" => "#{Tenants::Roots.path(root)}/#{file}" } }
      write, services, tunnel, volumes, access, key, old = %w[write services tunnel volumes access_control deploy_key old_keys].map { |type| { type => { "name" => "web-1", "tenant" => own } } }
      variables = { "tenant_root" => { "tenant" => own, "file" => "variables.tf" } }
      rules = [ { "access" => { "name" => "web-1" } }, { "tenant_access" => { "tenant" => own } } ]
      root_files = Generated::TenantRoot::FILES.map { { "tenant_root" => { "tenant" => own, "file" => _1 } } }
      protected = path.(own, "access_control_web-1.tf")
      moved = [ write, services, key, old, path.(from, "instance_web-1.tf"), path.(from, "instance_web-1.services.yml"), path.(from, "instance_web-1.deploy.pub"), path.(from, "instance_web-1.deploy.old"), rules.first ]
      { "request" => [ write, services, volumes, key, rules.last ], "resize" => [ write ], "services" => [ services, tunnel, rules.last, access, variables ],
        "retire" => [ *%w[tf deploy.pub deploy.old services.yml tunnel.tf].map { path.(own, "instance_web-1.#{_1}") }, protected, variables, volumes ],
        "access" => rules, "access_migrate" => rules.reverse, "tenant" => [ { "tenants" => {} }, rules.last, *root_files ], "tenant_root" => [ { "tenant_root" => { "tenant" => own, "step" => "delete" } } ],
        "move" => [ *moved, { "import" => { "name" => "web-1" } }, { "removed" => { "name" => "web-1" } } ],
        "tidy" => [ path.(own, "import_web-1.tf"), path.(from, "removed_web-1.tf") ], "revert" => [ *moved, path.(own, "import_web-1.tf"), path.(from, "removed_web-1.tf") ],
        "access_control" => [ access, protected, variables ], "access_list" => nil, "put_back" => nil,
        "volume_add" => [ write ], "volume_attach" => [ write, volumes ], "volume_grow" => [ write, volumes ], "volume_delete" => [ write, volumes ], "volume_detach" => [ write, volumes ],
        "rebuild" => [ write, key ], "rename" => [ write, services, tunnel, volumes, access, key, old, *rules, *%w[tf services.yml tunnel.tf deploy.pub deploy.old].map { path.(own, "instance_web-1.#{_1}") } ],
        "rail_move" => [ write, rules.last ], "deploy_key" => [ key, old ], "ssh_key" => [ { "personal_keys" => {} }, { "removed_keys" => {} } ] }
        .transform_values { |entries| Tenants::Roots.legacy?(own) ? entries&.-([ access, protected, variables, rules.last, *root_files ]) : entries } # only a new tenant has these
    end

    # The console merges a change only once both have a run on it, and gives up when none starts (Integrations::Github::REQUIRED).
    it "starts for every kind of change that the console opens a pull request for, and with the full workflows for a legacy tenant's deletion alone" do
      [ %w[shop legacy/lab], %w[legacy/lab shop] ].each do |own, from|
        files = FILES.(own, from)
        expect(files.keys).to match_array(ChangeRequest::KINDS)
        files.each do |kind, entries|
          change = ChangeRequest.new(kind:, root: own, source_root: from, files: entries || [ { kind => {} } ])
          next expect([ change.of_main?, change.recorded_paths ]).to eq([ true, [] ]), kind if entries.nil?

          expect(change.of_main?).to be(false), kind
          paths = change.recorded_paths
          expect(paths).to all(start_with("tf-config/")), kind
          next expect(paths).to eq([ Tenants::Roots.path(own) ]) if kind == "tenant_root" # a folder, whose files are below

          paths.each { |path| expect(started([ path ])).to eq(pairs.keys), "#{kind}: #{path}" }
        end
      end
      # Its folder's files are the first ones, written by hand, and what is left of the console's.
      hand = %w[backend.tf providers.tf variables.tf .terraform.lock.hcl README.md].map { "#{Tenants::Roots.path('legacy/lab')}/#{_1}" }
      hand.each { |path| expect(started([ path ])).to match_array(pairs.to_a.flatten), path }
      expect(started([ *hand, "tf-config/projects/lab/removed_web-1.tf" ])).to match_array(pairs.to_a.flatten)
      # And no other pull request has a job that only waits.
      %w[console/app/models/tenant.rb ansible/site.yml tf-config/modules/vm/main.tf docs/a.md].each { expect(started([ _1 ])).to eq(pairs.values), _1 }
    end

    it "has every check that the full workflows have for such a change, by the same steps" do
      own = ->(job) { job["steps"].filter_map { _1["uses"] }.grep(%r{\A\./}) }
      jobs = WORKFLOWS.dig("infra-ci-full.yml", "jobs")
      expect(own.(job("infra-ci.yml"))).to match_array(jobs.values_at("terraform", "providers", "wording").flat_map(&own))
      expect(jobs.values_at("terraform", "providers", "wording").map { _1["steps"].size }).to all(eq(2)) # the checkout and that
      inventory = jobs.dig("inventory", "steps").last["run"]
      expect(inventory).to eq("sh -eu ansible/tests/ci_inventory.sh")
      alone = job("infra-ci.yml")["steps"].find { _1["id"] == "inventory" }
      expect(alone["run"]).to end_with(" #{jobs.dig('inventory', 'container', 'image')} #{inventory}")
      expect(WORKFLOWS.dig("infra-ci-full.yml", "env")).to include(WORKFLOWS.dig("infra-ci.yml", "env"))
      order = job("infra-ci.yml")["steps"].map { _1["id"] }
      expect(order.index("inventory")).to be > order.index("terraform") # it leaves a root that no other check may see

      services = WORKFLOWS.dig("console-ci-full.yml", "jobs", "services")
      expect(job("console-ci.yml").slice("container", "services", "env", "runs-on")).to eq(services.slice("container", "services", "env", "runs-on"))
      expect(own.(job("console-ci.yml"))).to eq(own.(services))
      expect(job("console-ci.yml")["steps"].find { _1["id"] == "specs" }["with"]).to eq("specs" => "${{ steps.scope.outputs.specs }}")
    end

    it "is green only when each check it needed passed, and never on one that was skipped" do
      last = ->(file) { job(file)["steps"].last }
      expect(pairs.keys.map { last.(_1)["run"] }).to all(eq("exit 1"))
      infra = ->(outputs, **outcomes) { step_condition(last.("infra-ci.yml")["if"], outputs, **outcomes) }
      ran = { wording: "success", providers: "success", terraform: "success", inventory: "success" }
      expect(infra.({ generated: "true", inventory: "true" }, **ran)).to be(false)
      expect(infra.({ generated: "true", inventory: "false" }, **ran, inventory: "skipped")).to be(false)
      ran.each_key { |step| %w[skipped failure cancelled].each { |bad| expect(infra.({ generated: "true", inventory: "true" }, **ran, step => bad)).to be(true), "#{step} #{bad}" } }
      expect(infra.({ generated: "true", inventory: "" }, **ran, inventory: "skipped")).to be(true)

      console = ->(outputs, **outcomes) { step_condition(last.("console-ci.yml")["if"], outputs, **outcomes) }
      expect(console.({ generated: "true", specs: "" })).to be(false) # none reads them
      expect(console.({ generated: "true", specs: "spec/a_spec.rb" }, specs: "success")).to be(false)
      %w[skipped failure cancelled].each { expect(console.({ generated: "true", specs: "spec/a_spec.rb" }, specs: _1)).to be(true), _1 }

      # With other files too it is what the full workflow is, whatever ran here. No answer is no pass.
      [ infra, console ].each do |red|
        expect(red.({ generated: "false" }, full: "success")).to be(false)
        %w[skipped failure cancelled].each { expect(red.({ generated: "false" }, **ran, specs: "success", full: _1)).to be(true), _1 }
        expect(red.({}, **ran, specs: "success", full: "success")).to be(true)
      end
      pairs.each do |file, full|
        wait = job(file)["steps"].find { _1["id"] == "full" }
        expect(wait).to include("if" => "steps.scope.outputs.generated == 'false'", "run" => %(ruby console/bin/ci-full-result #{full} "#{Integrations::Github::REQUIRED.key(file)}"))
        expect(wait["env"].except("GH_TOKEN")).to eq("HEAD_SHA" => "${{ github.event.pull_request.head.sha }}", "HEAD_BRANCH" => "${{ github.head_ref }}", "HEAD_REPO" => "${{ github.event.pull_request.head.repo.full_name }}")
        checks = job(file)["steps"].select { _1["id"] && %w[scope full].exclude?(_1["id"]) }
        expect(checks.map { _1["if"] }).to all(start_with("steps.scope.outputs.generated == 'true'"))
      end
    end
  end

  # CI-PARALLEL: the specs in parts, at once, and one job that passes only when they are the whole suite. bin/ci-scope reads
  # that job's name among main's runs, so it can't pass on less.
  it "runs every part of the suite, and puts all of them together before it passes" do
    jobs = WORKFLOWS.dig("console-ci-full.yml", "jobs")
    parts = jobs.dig("specs", "strategy", "matrix", "part")
    expect(parts).to eq((1..parts.size).map { "#{_1}/#{parts.size}" })
    expect(jobs.dig("specs", "strategy")).to include("fail-fast" => false)
    run = jobs.dig("specs", "steps").find { _1["run"] == "bin/ci" }
    expect([ run["env"], jobs.dig("checks", "steps").find { _1["run"] == "bin/ci" }["env"] ]).to eq([ { "CI_PART" => "${{ matrix.part }}" }, { "CI_PART" => "checks" } ])
    kept = jobs.dig("specs", "steps").last
    expect(kept["with"]).to include("name" => "specs-${{ strategy.job-index }}", "path" => "console/tmp/ci-part", "if-no-files-found" => "error", "overwrite" => true)

    together = jobs.fetch("test")
    expect(together.values_at("name", "needs")).to eq([ "bin/ci", %w[changes checks specs] ]) # with no status function in its if, it needs each to pass
    taken, merge = together["steps"].last(2)
    expect(taken["with"]).to eq("pattern" => "specs-*", "path" => "console/tmp/ci-parts")
    expect(merge["run"]).to eq("bin/ci-specs merge #{parts.size} tmp/ci-parts")
    expect(jobs.values_at("checks", "specs", "test").flat_map { _1["steps"] }.select { _1.key?("if") }).to be_empty
  end

  it "pins every action to a commit" do
    WORKFLOWS.each do |name, workflow|
      workflow["jobs"].each_value do |job|
        Array(job["steps"]).filter_map { _1["uses"] }.each do |action|
          expect(action).to match(/@[0-9a-f]{40}\z/).or(match(%r{\A\./\.github/actions/(?:#{ACTIONS.keys.join("|")})\z})), "#{name} uses #{action} without a pinned commit"
        end
      end
    end
    ACTIONS.each do |name, action|
      expect(action.dig("runs", "using")).to eq("composite")
      action.dig("runs", "steps").each { |step| expect(step["uses"]).to match(/@[0-9a-f]{40}\z/).or(be_nil), "#{name} uses #{step['uses']} without a pinned commit" }
    end
    updates = YAML.safe_load_file(Rails.root.join("../.github/dependabot.yml"))["updates"].find { _1["package-ecosystem"] == "github-actions" }
    expect(updates["directories"]).to eq([ "/", "/.github/actions/*" ]) # Dependabot looks for no action.yml under / by itself
  end

  it "gives secrets only to the steps that need them, never the deploy job's whole environment" do
    env = WORKFLOWS.fetch("deploy.yml").dig("jobs", "deploy", "env")
    expect(env.values.grep(/secrets\./)).to be_empty
  end
end
