require "rails_helper"
require "rake"

# bin/rails instances:protect and instances:unprotect (P1-IMPORT, FR-1.2).
RSpec.describe "instances tasks" do
  before(:all) { Rails.application.load_tasks if Rake::Task.tasks.none? { _1.name == "instances:protect" } }

  let!(:lb) { Instance.create!(tenant: "legacy/platform", name: "lb", address: "module.lb") }

  def run(name, env)
    saved = env.keys.index_with { ENV[_1] }
    env.each { ENV[_1] = _2 }
    output = StringIO.new
    stdout, $stdout = $stdout, output
    Rake::Task[name].tap(&:reenable).invoke
    output.string
  ensure
    $stdout = stdout
    saved.each { ENV[_1] = _2 }
  end

  it "protects and unprotects, auditing each change once" do
    expect(run("instances:protect", "TENANT" => "legacy/platform", "NAME" => "lb")).to eq("lb in platform (Legacy) is protected.\n")
    expect(run("instances:protect", "TENANT" => "legacy/platform", "NAME" => "lb")).to eq("No change.\n")
    expect(lb.reload.protected).to be(true)
    expect(run("instances:unprotect", "TENANT" => "legacy/platform", "NAME" => "lb")).to eq("lb in platform (Legacy) is no longer protected.\n")
    expect(AuditEvent.order(:id).pluck(:action, :target_label, :changeset)).to eq([
      [ "instance.protected", "lb in platform (Legacy)", { "protected" => [ false, true ] } ],
      [ "instance.unprotected", "lb in platform (Legacy)", { "protected" => [ true, false ] } ]
    ])
  end

  # abort prints its message to stderr: captured here, so it is checked and kept out of the CI log.
  it "refuses an instance it doesn't know" do
    expect { run("instances:protect", "TENANT" => "legacy/platform", "NAME" => "nope") }
      .to raise_error(SystemExit).and output("No instance nope in legacy/platform: refresh the Instances page first\n").to_stderr
  end
end
