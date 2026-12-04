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

  def self_hosted?(job) = Array(job["runs-on"]).any? { _1.to_s.include?("self-hosted") }

  it "finds the workflows" do
    expect(WORKFLOWS.keys).to include("console-ci.yml", "deploy.yml")
  end

  it "uses the self-hosted runner in no workflow a pull request can start" do
    WORKFLOWS.each do |name, workflow|
      next unless triggers(workflow).any? { _1.start_with?("pull_request") || _1 == "issue_comment" }

      expect(workflow["jobs"].values.select { self_hosted?(_1) }).to be_empty, "#{name} runs pull-request code on the self-hosted runner"
    end
  end

  it "deploys only after Console CI on main, or by hand, and on the runner only in the console environment" do
    deploy = WORKFLOWS.fetch("deploy.yml")
    expect(triggers(deploy)).to contain_exactly("workflow_run", "workflow_dispatch")
    expect((deploy["on"] || deploy[true])["workflow_run"]).to include("workflows" => [ "Console CI" ], "branches" => [ "main" ])
    expect(deploy.dig("jobs", "gate", "if")).to include("workflow_run.event == 'push'", "head_repository.full_name == github.repository")
    runners = deploy["jobs"].select { |_, job| self_hosted?(job) }
    expect(runners.keys).to eq([ "deploy" ])
    expect(runners["deploy"].dig("environment", "name")).to eq("console")
    expect(runners["deploy"]["permissions"]).to eq("contents" => "read", "packages" => "read")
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
