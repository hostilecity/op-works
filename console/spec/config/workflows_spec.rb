require "rails_helper"

# GitHub Actions (issue #50, P1-DEPLOY): pull-request code never runs on the self-hosted runner, which can reach the
# LAN and the console VM. Only the Deploy workflow uses it, after Console CI's runs on main, in its protected environment.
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

  it "runs every job of a workflow a pull request can start on GitHub's hosted runners, with no reusable workflow" do
    WORKFLOWS.each do |name, workflow|
      next unless pull_request_triggered?(workflow)

      workflow["jobs"].each do |job_name, job|
        expect(job["uses"]).to be_nil, "#{name}: #{job_name} calls a reusable workflow, which could pick any runner"
        expect(hosted?(job)).to be(true), "#{name}: #{job_name} runs-on #{job['runs-on'].inspect}, not one of GitHub's hosted runners"
      end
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

  it "counts only GitHub's hosted images as hosted" do
    expect([ "ubuntu-24.04", "ubuntu-latest", "macos-15" ].map { hosted?("runs-on" => _1) }).to all(be(true))
    expect([ "self-hosted", "homelab", [ "ubuntu-24.04" ], "${{ inputs.runner }}", { "group" => "x" } ].map { hosted?("runs-on" => _1) }).to all(be(false))
  end

  it "deploys only after Console CI on main, or by hand, and on the runner only in the console environment, fetching Kamal by checksum" do
    deploy = WORKFLOWS.fetch("deploy.yml")
    expect(triggers(deploy)).to contain_exactly("workflow_run", "workflow_dispatch")
    expect((deploy["on"] || deploy[true])["workflow_run"]).to include("workflows" => [ "Console CI" ], "branches" => [ "main" ])
    expect(deploy.dig("jobs", "gate", "if")).to include("workflow_run.event == 'push'", "head_repository.full_name == github.repository")
    runners = deploy["jobs"].select { |_, job| self_hosted?(job) }
    expect(runners.keys).to eq([ "deploy" ])
    expect(runners["deploy"].dig("environment", "name")).to eq("console")
    expect(runners["deploy"]["permissions"]).to eq("contents" => "read", "packages" => "read")
    expect(deploy.dig("jobs", "kamal-gems", "steps").map { _1["run"] }.compact.join).to include("bin/fetch-kamal-gems console/Gemfile.lock")
    resume = runners["deploy"]["steps"].find { _1["run"].to_s.include?("deploy-pause resume") }
    expect(resume["if"]).to eq("failure() || cancelled()")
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
