require "rails_helper"

# Pre-registering a requested VM's host in fleet-cmdb (ADR 0014, FR-2.2), against its operator API, stubbed.
RSpec.describe Runs::FleetPreregisterJob do
  let(:operator) { create(:operator) }
  let(:credential) { "svc_#{'a' * 20}.#{'s' * 43}" }
  let(:api) { "https://fleet.example.lan/api/operator/v1" }
  let(:token) { "T" * 43 }
  let(:write) do
    { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "fleet_agent" => true,
                   "image_ovf" => "/rails/storage/images/d.ova" } }
  end
  let!(:change) { ChangeRequest.propose!(project: "fleet", title: "Request stg-fleet (fleet)", files: [ write ], actor: operator) }
  let(:run) { change.fleet_run }
  let(:host) { { id: 412, name: "stg-fleet", hostname: "stg-fleet", enrollment_state: "pending", liveness: nil, agent_version: nil, first_seen_at: nil, last_seen_at: nil, tags: [], managed: true } }

  before { Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan" }, secret: credential, actor: operator) } }

  def json(body, status: 200, headers: {}) = { status:, body: body.to_json, headers: { "Content-Type" => "application/json" }.merge(headers) }

  def error(code, status:, **extra) = json({ error: { code:, message: "words", request_id: "r1", **extra } }, status:)

  def issued(id = 412) = json({ host: host.merge(id:), enrollment_token: { token:, expires_at: "2026-12-06T12:00:00Z" } }, status: 201)

  def lines = run.reload.log_lines.pluck(:text)

  it "is a catalog job for a request's change, started by the request in place of the propose run" do
    expect(change).to have_attributes(state: "proposing", fleet_state: "registering")
    expect(run).to have_attributes(job_type: "fleet_preregister", project: "fleet", parameters: { "project" => "fleet", "change_request" => change.id })
    expect(Run.where(job_type: "propose")).to be_empty
    retire = ChangeRequest.create!(project: "fleet", title: "Retire", kind: "retire", files: [ { "delete" => "tf-config/projects/fleet/instance_sandbox.tf" } ], **ChangeRequest.requested_by(operator))
    expect { Runs.start!(job_type: "fleet_preregister", parameters: { project: "fleet", change_request: retire.id }, actor: operator) }
      .to raise_error(Runs::Refused) { expect(_1.errors).to eq("change_request" => "is a retire, not a request") }
    expect { Runs.start!(job_type: "fleet_preregister", parameters: { project: "shadetree", change_request: change.id }, actor: operator) }
      .to raise_error(Runs::Refused) { expect(_1.errors).to eq("change_request" => "is for another project") }
  end

  it "pre-registers the host, seals its token to the worker, keeps it out of the log, and starts the propose run" do
    stub = stub_request(:post, "#{api}/hosts").with(body: { name: "stg-fleet", hostname: "stg-fleet", description: "Requested in the Homelab Cloud console (change ##{change.id}, project fleet)." }.to_json,
                                                     headers: { "Authorization" => "Bearer #{credential}" }).to_return(issued)
    described_class.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
    expect(stub).to have_been_made.once
    expect(change.reload).to have_attributes(state: "proposing", fleet_state: "registered", fleet_host_id: 412, token: token)
    expect(change.token_box).not_to include(token)
    expect(change.token_saved_at).to be_within(1.minute).of(Time.current)
    expect(Run.find_by!(job_type: "propose")).to have_attributes(parameters: { "project" => "fleet", "change_request" => change.id }, started_by_id: operator.id)
    expect(lines.join("\n")).to include("Pre-registering stg-fleet in fleet-cmdb", "fleet-cmdb host #412 is pending")
    expect(lines.join("\n") + run.secret_names.to_json).not_to include(token)
    expect(lines.join("\n")).not_to include(credential)
  end

  it "asks for a new token when its own pending host exists already, after a lost answer or an expired token (retry-safe)" do
    stub_request(:post, "#{api}/hosts").to_return(error("host_exists", status: 409, host_id: 412))
    renew = stub_request(:post, "#{api}/hosts/412/enrollment_token").with(body: "{}").to_return(issued)
    described_class.perform_now(run.id)
    expect(renew).to have_been_made.once
    expect(change.reload).to have_attributes(fleet_state: "registered", fleet_host_id: 412, token: token)
    expect(lines.join("\n")).to include("fleet-cmdb already has a host named stg-fleet (#412): asking for a new token")
  end

  {
    "not_found" => [ 404, "fleet-cmdb already has a host named stg-fleet (#377) that the console didn't pre-register. Retire it in fleet-cmdb, or request another name" ],
    "host_enrolled" => [ 409, "fleet-cmdb's host stg-fleet (#377) has enrolled an agent already, so it isn't a new VM's" ],
    "host_retired" => [ 409, "was retired while the console asked for its token: pre-register again" ]
  }.each do |code, (status, message)|
    it "fails the change and says what to do when an existing host isn't one to reuse (#{code})" do
      stub_request(:post, "#{api}/hosts").to_return(error("host_exists", status: 409, host_id: 377))
      stub_request(:post, "#{api}/hosts/377/enrollment_token").to_return(error(code, status:))
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused")
      expect(change.reload).to have_attributes(state: "failed", fleet_state: "register_failed", fleet_note: include(message), failure: "fleet-cmdb: #{change.fleet_note}",
                                               token_box: nil)
      expect(change.new_token?).to be(true)
      expect(Run.where(job_type: "propose")).to be_empty
    end
  end

  {
    [ 409, "too_many_pending_hosts" ] => [ "refused", "as many pending hosts that never enrolled as fleet-cmdb allows it" ],
    [ 401, "unauthorized" ] => [ "error", "fleet-cmdb refused the console's service credential: it expired, or was revoked or replaced. Save the current one in Settings, Integrations" ],
    [ 403, "scope_required" ] => [ "error", "lacks the scope this needs. Replace it in fleet-cmdb with hosts:preregister, hosts:read and hosts:retire" ],
    [ 503, "overloaded" ] => [ "error", "fleet-cmdb is busy (it asked to wait 120 seconds): try again" ],
    [ 400, "validation_failed" ] => [ "refused", "fleet-cmdb answered HTTP 400 (validation_failed)" ]
  }.each do |(status, code), (reason, message)|
    it "fails the change without a token when fleet-cmdb refuses (#{code})" do
      stub_request(:post, "#{api}/hosts").to_return(json({ error: { code: } }, status:, headers: { "Retry-After" => "120" }))
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: reason)
      expect(change.reload).to have_attributes(state: "failed", fleet_state: "register_failed", fleet_note: include(message))
    end
  end

  it "fails the change when fleet-cmdb can't be reached, isn't set up, or the credential can't be opened" do
    stub_request(:post, "#{api}/hosts").to_raise(Errno::ECONNREFUSED)
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(change.reload).to have_attributes(fleet_state: "register_failed", fleet_note: "fleet-cmdb couldn't be reached: couldn't reach fleet.example.lan (ECONNREFUSED)")

    change.request_token!(actor: operator)
    allow_any_instance_of(Integration).to receive(:credential).and_raise(CredentialBox::Unreadable)
    described_class.perform_now(change.reload.fleet_run_id)
    expect(change.reload).to have_attributes(state: "failed", fleet_note: "fleet-cmdb's saved credential can't be opened by this worker: save it again in Settings, Integrations")

    change.request_token!(actor: operator)
    Integration.for("fleet_cmdb").destroy!
    described_class.perform_now(change.reload.fleet_run_id)
    expect(change.reload).to have_attributes(state: "failed", fleet_note: "fleet-cmdb isn't set up in Settings, Integrations")
  end

  it "keeps nothing when the change moved on while fleet-cmdb answered, and fails on an unexpected error" do
    stub_request(:post, "#{api}/hosts").to_return(issued)
    change.update_columns(state: "rejected")
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "rejected", token_box: nil)
    expect(lines.last).to eq("Failed: the change moved on while fleet-cmdb answered: its token wasn't kept")

    change.update_columns(state: "failed", fleet_state: "register_failed")
    change.request_token!(actor: operator)
    allow_any_instance_of(Integrations::FleetCmdb).to receive(:preregister).and_raise(NoMethodError)
    described_class.perform_now(change.reload.fleet_run_id)
    expect(change.reload).to have_attributes(state: "failed", fleet_note: "the worker hit an error (NoMethodError)")
  end

  it "refuses a request whose VM has no agent" do
    change.update_columns(files: [ { "write" => write["write"].merge("fleet_agent" => false) } ])
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "failed", fleet_note: "change ##{change.id} doesn't install the fleet agent")
  end

  it "fails the change when the worker stops under it, and offers to pre-register again" do
    run.update_columns(state: "running", heartbeat_at: 5.minutes.ago)
    Runs.recover_interrupted!
    expect(change.reload).to have_attributes(state: "failed", fleet_state: "register_failed", fleet_note: include("Interrupted"))
    expect(change.new_token?).to be(true)
  end
end
