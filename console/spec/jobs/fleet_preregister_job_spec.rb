require "rails_helper"

# Pre-registering a requested VM's host in fleet-cmdb (ADR 0015, FR-2.2), against its operator API, stubbed.
RSpec.describe Runs::FleetPreregisterJob do
  before { stub_fleet_cmdb_dashboard }
  let(:operator) { create(:operator) }
  let(:credential) { "svc_#{'a' * 20}.#{'s' * 43}" }
  let(:api) { "https://fleet.example.lan/api/operator/v1" }
  let(:token) { "T" * 43 }
  let(:write) do
    { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "fleet_agent" => true,
                   "image_ovf" => "/rails/storage/images/d.ova" } }
  end
  let!(:change) { ChangeRequest.propose!(root: "legacy/fleet", title: "Request stg-fleet in fleet (Legacy)", files: [ write ], actor: operator) }
  let(:run) { change.fleet_run }
  let(:host) { { id: 412, name: "stg-fleet", hostname: "stg-fleet", enrollment_state: "pending", liveness: nil, agent_version: nil, first_seen_at: nil, last_seen_at: nil, tags: [], managed: true } }

  before { Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan" }, secret: credential, actor: operator) } }

  def json(body, status: 200, headers: {}) = { status:, body: body.to_json, headers: { "Content-Type" => "application/json" }.merge(headers) }

  def error(code, status:, **extra) = json({ error: { code:, message: "words", request_id: "r1", **extra } }, status:)

  def issued(id = 412) = json({ host: host.merge(id:), enrollment_token: { token:, expires_at: "2026-12-06T12:00:00Z" } }, status: 201)

  def lines = run.reload.log_lines.pluck(:text)

  it "is a catalog job for a request's change, started by the request in place of the propose run" do
    expect(change).to have_attributes(state: "proposing", fleet_state: "registering")
    expect(run).to have_attributes(job_type: "fleet_preregister", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "change_request" => change.id })
    expect(Run.where(job_type: "propose")).to be_empty
    retire = ChangeRequest.create!(root: "legacy/fleet", title: "Retire", kind: "retire", files: [ { "delete" => "tf-config/projects/fleet/instance_sandbox.tf" } ], **ChangeRequest.requested_by(operator))
    expect { Runs.start!(job_type: "fleet_preregister", parameters: { tenant: "legacy/fleet", change_request: retire.id }, actor: operator) }
      .to raise_error(Runs::Refused) { expect(_1.errors).to eq("change_request" => "is a retire, not a request") }
    expect { Runs.start!(job_type: "fleet_preregister", parameters: { tenant: "legacy/shadetree", change_request: change.id }, actor: operator) }
      .to raise_error(Runs::Refused) { expect(_1.errors).to eq("change_request" => "is for another tenant") }
  end

  it "pre-registers the host, seals its token to the worker, keeps it out of the log, and starts the propose run" do
    stub = stub_request(:post, "#{api}/hosts").with(body: { name: "stg-fleet", hostname: "stg-fleet", description: "Requested in the Homelab Cloud console (change ##{change.id}, tenant fleet (Legacy))." }.to_json,
                                                     headers: { "Authorization" => "Bearer #{credential}" }).to_return(issued)
    described_class.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
    expect(stub).to have_been_made.once
    expect(change.reload).to have_attributes(state: "proposing", fleet_state: "registered", fleet_host_id: 412, token: token)
    expect(change.token_box).not_to include(token)
    expect(change.token_saved_at).to be_within(1.minute).of(Time.current)
    expect(Run.find_by!(job_type: "propose")).to have_attributes(parameters: { "root" => "legacy/fleet", "change_request" => change.id }, started_by_id: operator.id)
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
    "host_enrolled" => [ 409, "fleet-cmdb's host stg-fleet (#377) has enrolled an agent already, so it isn't a new instance's" ],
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
    [ 403, "scope_required" ] => [ "error", "lacks the scope this needs (hosts:read, hosts:preregister and hosts:retire). Replace keeps a credential's scopes, so this needs a new credential" ],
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

  it "keeps the token it got out of the log, even when something echoes it" do
    stub_request(:post, "#{api}/hosts").to_return(issued)
    allow(Runs).to receive(:start!).and_wrap_original do |original, **args|
      raise Runs::Failure.new("error", "echo #{token}") if args[:job_type] == "propose" # a stand-in for anything that might echo it

      original.(**args)
    end
    described_class.perform_now(run.id)
    expect(lines.last).to eq("Failed: echo [fleet_token]")
  end

  it "records fleet-cmdb's expiry and closes approval at whichever deadline comes first (review R107-6)" do
    travel_to(Time.utc(2026, 12, 5, 12)) do
      stub_request(:post, "#{api}/hosts").to_return(json({ host:, enrollment_token: { token:, expires_at: "2026-12-05T20:00:00Z" } }, status: 201))
      described_class.perform_now(run.id)
      expect(change.reload).to have_attributes(token_expires_at: Time.utc(2026, 12, 5, 20), approve_by: Time.utc(2026, 12, 5, 19))
      change.update_columns(token_expires_at: Time.utc(2026, 12, 7))
      expect(change.approve_by).to eq(Time.utc(2026, 12, 6, 11)) # 23 hours after sealing
    end
    travel_to(Time.utc(2026, 12, 5, 19, 30)) do
      change.update_columns(token_expires_at: Time.utc(2026, 12, 5, 20))
      expect(change.token_expired?).to be(true)
      ChangeRequest.forget_expired_tokens!(now: Time.utc(2026, 12, 5, 20, 1))
      expect(change.reload).to have_attributes(token_box: nil, token_saved_at: nil, token_expires_at: nil)
    end
  end

  it "seals once: a second answer for a change already registered keeps nothing and starts no second propose run" do
    stub_request(:post, "#{api}/hosts").to_return(issued)
    described_class.perform_now(run.id)
    box = change.reload.token_box
    expect(change.registered!(host_id: 413, token: "U" * 43, expires_at: 1.day.from_now)).to be(false)
    expect(change.reload).to have_attributes(token_box: box, fleet_host_id: 412)
    expect(Run.where(job_type: "propose").count).to eq(1)
    expect { Runs.start!(job_type: "fleet_preregister", parameters: { tenant: "legacy/fleet", change_request: change.id }, actor: operator) }.not_to raise_error # still proposing
    change.update_columns(state: "waiting_for_approval")
    expect { Runs.start!(job_type: "fleet_preregister", parameters: { tenant: "legacy/fleet", change_request: change.id }, actor: operator) }
      .to raise_error(Runs::Refused) { expect(_1.errors["change_request"]).to start_with("is waiting for approval, not proposing") }
  end

  # The reviewer's case (R107-B2): A (fleet, web) failed to pre-register; B (shadetree, web) holds the host with its sealed
  # token. Pre-registering A again must never take B's host, which would undo B's token without anyone seeing.
  describe "a name another change holds" do
    let(:web) { write["write"].merge("name" => "web") }
    let!(:a) do
      change.update_columns(state: "rejected")
      ChangeRequest.propose!(root: "legacy/fleet", title: "Request web in fleet (Legacy)", files: [ { "write" => web } ], actor: operator).tap do |a|
        a.update_columns(state: "failed", fleet_state: "register_failed")
      end
    end
    let!(:b) do
      ChangeRequest.create!(root: "legacy/shadetree", title: "Request web in shadetree (Legacy)", state: "waiting_for_approval", files: [ { "write" => web } ], fleet_state: "registered",
                            fleet_host_id: 500, **ChangeRequest.requested_by(operator)).tap { _1.seal_token!(token) }
    end

    it "won't pre-register again while the name is taken in any project, and never takes a host a live change holds" do
      expect(a.request_token!(actor: operator)).to be(false)
      Instance.create!(tenant: "legacy/platform", name: "web", address: "module.web", in_git: true, in_state: true)
      b.update_columns(state: "applied", merge_sha: "e" * 40, merged_at: Time.current, token_box: nil, token_saved_at: nil) # its apply used the token
      expect(a.request_token!(actor: operator)).to be(false) # an instance has the name
      Instance.update_all(removed_at: Time.current)
      expect(a.request_token!(actor: operator)).to be(true)

      stub_request(:post, "#{api}/hosts").to_return(error("host_exists", status: 409, host_id: 500))
      described_class.perform_now(a.reload.fleet_run_id)
      expect(a_request(:post, "#{api}/hosts/500/enrollment_token")).not_to have_been_made
      expect(a.reload).to have_attributes(state: "failed", fleet_state: "register_failed",
                                          fleet_note: "fleet-cmdb's host web (#500) belongs to change ##{b.id}, which is still in progress or merged: nothing was taken from it. Finish or reject that change, or request another name")
    end

    it "reuses a host only a rejected change held, as requesting the name again does (owner, 2026-12-05)" do
      b.update!(state: "rejected", token_box: nil, token_saved_at: nil) # as reject! leaves it
      expect(a.request_token!(actor: operator)).to be(true)
      stub_request(:post, "#{api}/hosts").to_return(error("host_exists", status: 409, host_id: 500))
      stub_request(:post, "#{api}/hosts/500/enrollment_token").to_return(issued(500))
      described_class.perform_now(a.reload.fleet_run_id)
      expect(a.reload).to have_attributes(fleet_state: "registered", fleet_host_id: 500)
    end
  end

  # The reviewer's case (R107-S1): A's apply stopped around the merge, so A is failed but keeps its sealed token for Plan
  # again. Another project's request for the same name must neither pass the name check nor take A's host.
  it "counts a failed change that still holds its sealed token as the holder of its name and host" do
    change.update_columns(state: "applying", fleet_state: "registered", fleet_host_id: 412, approved_plan_hash: "f" * 64, approved_at: Time.current, pr_number: 7)
    change.seal_token!(token)
    change.failed!(from: "applying", message: "interrupted around the merge")
    expect(change.reload).to have_attributes(state: "failed", plan_again?: true, merge_sha: nil)
    expect(change.token_box).to be_present

    form = VmRequest.new(tenant: "legacy/shadetree", name: "stg-fleet", size: "custom", vcpus: 1, memory_gb: 2, disk_gb: 40)
    form.validate
    expect(form.errors[:name].sole).to match(/\Astg-fleet is already requested in tenant fleet \(Legacy\) \(change #\d+\)\z/)
    other = ChangeRequest.create!(root: "legacy/shadetree", title: "Request stg-fleet in shadetree (Legacy)", files: [ write ], fleet_state: "registering", **ChangeRequest.requested_by(operator))
    expect(other.name_in_use?).to be(true)
    other.update!(fleet_run: Runs.start!(job_type: "fleet_preregister", parameters: { tenant: "legacy/shadetree", change_request: other.id }, actor: operator))
    stub_request(:post, "#{api}/hosts").to_return(error("host_exists", status: 409, host_id: 412))
    described_class.perform_now(other.fleet_run_id)
    expect(a_request(:post, "#{api}/hosts/412/enrollment_token")).not_to have_been_made
    expect(other.reload).to have_attributes(state: "failed", fleet_note: include("belongs to change ##{change.id}"))
    expect(change.reload.token).to eq(token)
  end

  it "never takes a host an open change holds (review R107-N2)" do
    holder = ChangeRequest.create!(root: "legacy/shadetree", title: "Request stg-fleet in shadetree (Legacy)", state: "proposing", files: [ write ], fleet_state: "registering", fleet_host_id: 412,
                                   **ChangeRequest.requested_by(operator))
    stub_request(:post, "#{api}/hosts").to_return(error("host_exists", status: 409, host_id: 412))
    described_class.perform_now(run.id)
    expect(a_request(:post, "#{api}/hosts/412/enrollment_token")).not_to have_been_made
    expect(change.reload.fleet_note).to include("belongs to change ##{holder.id}, which is still in progress or merged")
  end

  it "names the retire whose fleet-cmdb step left the old VM's host behind, as the way out (review R107-S2)" do
    old = ChangeRequest.create!(root: "legacy/fleet", title: "Request stg-fleet", state: "applied", files: [ write ], fleet_host_id: 412, merge_sha: "a" * 40, merged_at: 3.days.ago,
                                **ChangeRequest.requested_by(operator))
    retire = ChangeRequest.create!(root: "legacy/fleet", title: "Retire stg-fleet", kind: "retire", state: "applied", files: [ { "delete" => old.target_path } ], fleet_host_id: 412,
                                   fleet_state: "retire_failed", merge_sha: "b" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator))
    stub_request(:post, "#{api}/hosts").to_return(error("host_exists", status: 409, host_id: 412))
    described_class.perform_now(run.id)
    expect(change.reload.fleet_note).to eq("fleet-cmdb's host stg-fleet (#412) is the old instance's: change ##{retire.id} retired that instance, but not its host in fleet-cmdb. " \
                                          "Use \"Retire in fleet-cmdb again\" on change ##{retire.id}, or retire host #412 in fleet-cmdb, then pre-register again")
    expect(retire.reload.fleet_retire_again?).to be(true) # the way out it names is open: this request failed, so the name is free
  end

  it "asks a merged change's new token without the name check, since its own instance has the name (review R107-N2)" do
    change.update_columns(state: "failed", merge_sha: "c" * 40, merged_at: Time.current, fleet_state: "register_failed", fleet_host_id: 412)
    Instance.create!(tenant: "legacy/fleet", name: "stg-fleet", address: "module.stg-fleet", in_git: true, in_state: false)
    expect(change.name_in_use?).to be(true)
    expect(change.request_token!(actor: operator)).to be(true)
  end

  it "says a merged change whose VM enrolled needs nothing more, rather than to retire its host (review R107-5)" do
    change.update_columns(merge_sha: "c" * 40, fleet_host_id: 412)
    stub_request(:post, "#{api}/hosts").to_return(error("host_exists", status: 409, host_id: 412))
    stub_request(:post, "#{api}/hosts/412/enrollment_token").to_return(error("host_enrolled", status: 409))
    described_class.perform_now(run.id)
    expect(change.reload.fleet_note).to eq("fleet-cmdb's host stg-fleet (#412) has enrolled: the instance exists and its agent runs, so it needs no new token. " \
                                          "Refresh Instances to see it; this change needs nothing more")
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
