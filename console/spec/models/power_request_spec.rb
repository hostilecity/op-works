require "rails_helper"

# What stops a stop or a start (INSTANCE-POWER): a reboot's reasons (reboot_request_spec.rb), in its own words, and its power.
RSpec.describe PowerRequest do
  let(:operator) { create(:operator) }
  let!(:tenant) { new_tenant!("app", posture: "public", root_written: true, interface_identifier: "opt8") }
  let!(:web) { Instance.create!(tenant: "app", name: "web-1", address: "module.web-1", in_git: true, in_state: true, power_state: "on", observed_at: Time.current) }

  before { Integration.transaction { Integration.for("vsphere").change!(settings: { server: "esxi.lan", user: "svc-console" }, secret: "vsphere-#{'p' * 20}", actor: operator) } }

  def request(turn = "off") = described_class.new(instance: web.reload, turn:)

  def run!(type, **parameters)
    Run.create!(job_type: type, state: "running", root: "app", parameters: { "tenant" => "app", "instance" => "web-1", **parameters.stringify_keys }, **Run.starter_columns(operator))
  end

  it "stops one that runs, a protected one too, and starts one that is off, each audited with who asked" do
    web.update!(protected: true)
    run = request.submit!(actor: operator)
    expect(run).to have_attributes(job_type: "power", state: "queued", parameters: { "tenant" => "app", "instance" => "web-1", "turn" => "off" })
    expect(AuditEvent.where(action: "instance.stop_requested").sole).to have_attributes(actor_label: operator.email, changeset: { "run" => run.id })
    run.update_columns(state: "succeeded")
    web.update!(power_state: "off")
    expect(request("on").submit!(actor: operator).parameters).to include("turn" => "on")
    expect(AuditEvent.where(action: "instance.start_requested").count).to eq(1)
  end

  it "says why it can't: it is so already, suspended, or something is at work on it" do
    expect(request("on").stop).to have_attributes(short: "Running already", message: "web-1 is running already.", why: "it is on already")
    run = run!("backup_now")
    expect(request.stop).to have_attributes(short: "Stop after [the backup]", target: run, message: "The backup is still running. Stop web-1 when that's done.", why: "the backup is running")
    expect(request.submit!(actor: operator)).to be_nil
    expect(AuditEvent.where(action: "instance.stop_requested")).to be_empty
    run.update_columns(state: "succeeded")
    web.update!(power_state: "off")
    expect(request.stop).to have_attributes(short: "Off already", message: "web-1 is off already.")
    web.update!(power_state: "suspended")
    expect([ request.stop.short, request("on").stop.short ]).to eq([ "Suspended: can't stop", "Suspended: can't start" ])
    web.update!(power_state: nil)
    expect([ request.stop, request("on").stop ]).to eq([ nil, nil ]) # the worker reads it live
  end

  it "waits for a reboot, a stop and a start, by their names, and each of them for it" do
    { run!("reboot") => "reboot", run!("power", turn: "off") => "stop", run!("power", turn: "on") => "start", run!("power", turn: "on", look_only: true) => "check" }.each do |run, noun|
      Run.where.not(id: run.id).update_all(state: "succeeded")
      run.update_columns(state: "running")
      expect(request.stop.short).to eq("Stop after [the #{noun}]")
      expect(RebootRequest.new(instance: web).stop.short).to eq("Reboot after [the #{noun}]")
    end
  end

  it "never stops the console's own instance" do
    allow(MoveRequest).to receive(:console_vm?).and_return(true)
    expect(request.stop).to have_attributes(short: "Runs this console: stop it in ESXi", message: "web-1 runs this console: stop it in ESXi.")
    expect(request.submit!(actor: operator)).to be_nil
  end

  it "knows whether GitHub jobs wait for its runner" do
    expect(request.runner?).to be(false)
    InstanceService.create!(tenant: "app", name: "web-1", state: "generated", services: { "github_runner" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
    expect(request.runner?).to be(true)
  end

  it "keeps a backup from the console out while it stops or starts" do
    { "off" => "stopping", "on" => "starting" }.each do |turn, doing|
      run = run!("power", turn:)
      expect { Runs.back_up_now!(tenant: "app", name: "web-1", actor: operator) }.to raise_error(Runs::Rebooting, "web-1 is #{doing}: back it up when that's done.")
      run.update_columns(state: "succeeded")
    end
  end
end
