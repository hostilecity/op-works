require "rails_helper"

# Retiring an applied retire's host in Fleet Security (ADR 0015, FR-2.3), against its operator API, stubbed. The VM is gone
# already: whatever happens here leaves the change applied. Only the host the console pre-registered for this VM is
# retired, by the id its request stored (review R107-B1).
RSpec.describe Runs::FleetRetireJob do
  let(:operator) { create(:operator) }
  let(:credential) { "svc_#{'a' * 20}.#{'s' * 43}" }
  let(:api) { "https://fleet.example.lan/api/operator/v1" }
  let(:sandbox) do
    { "write" => { "name" => "sandbox", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "fleet_agent" => true,
                   "image_ovf" => "/rails/storage/images/d.ova" } }
  end
  let(:host_id) { 245 }
  let(:change) do
    ChangeRequest.create!(root: "legacy/fleet", title: "Retire sandbox in fleet (Legacy)", kind: "retire", state: "applied", files: [ { "delete" => "tf-config/projects/fleet/instance_sandbox.tf" } ],
                          fleet_host_id: host_id, **ChangeRequest.requested_by(operator))
  end
  let(:run) { change.reload.fleet_run }

  before do
    Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan", dashboard_url: "https://fleet.example.com" }, secret: credential, actor: operator) }
    change.retire_fleet_host!(actor: operator)
  end

  def json(body, status: 200) = { status:, body: body.to_json, headers: { "Content-Type" => "application/json" } }

  def host(id, managed:, state: "active") = { id:, name: "sandbox", hostname: "sandbox", enrollment_state: state, liveness: nil, agent_version: nil, first_seen_at: nil, last_seen_at: nil, tags: [], managed: }

  def hosts(*list) = stub_request(:get, "#{api}/hosts?hostname=sandbox").with(headers: { "Authorization" => "Bearer #{credential}" }).to_return(json({ hosts: list, next_after: nil }))

  def retiring(id) = stub_request(:post, "#{api}/hosts/#{id}/retire").with(body: { hostname: "sandbox" }.to_json, headers: { "Authorization" => "Bearer #{credential}" })

  def lines = run.reload.log_lines.pluck(:text)

  # Another run for the change, as a retry starts one.
  def again
    change.update_columns(fleet_state: "retiring")
    change.update!(fleet_run: Runs.start!(job_type: "fleet_retire", parameters: { tenant: "legacy/fleet", change_request: change.id }, actor: operator))
    described_class.perform_now(change.fleet_run_id)
  end

  it "is a catalog job for an applied retire only, never one whose VM may still exist" do
    expect(change.reload).to have_attributes(fleet_state: "retiring")
    expect(run).to have_attributes(job_type: "fleet_retire", parameters: { "tenant" => "legacy/fleet", "change_request" => change.id })
    request = ChangeRequest.create!(root: "legacy/fleet", title: "R", state: "applied", files: [ sandbox ], **ChangeRequest.requested_by(operator))
    expect { Runs.start!(job_type: "fleet_retire", parameters: { tenant: "legacy/fleet", change_request: request.id }, actor: operator) }
      .to raise_error(Runs::Refused) { expect(_1.errors).to eq("change_request" => "is a request, not a retire or services") }
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    edit = ChangeRequest.create!(root: "legacy/fleet", title: "S", kind: "services", state: "applied", files: [ { "services" => { "name" => "sandbox", "services" => {} } } ],
                                 **ChangeRequest.requested_by(operator))
    expect { Runs.start!(job_type: "fleet_retire", parameters: { tenant: "legacy/fleet", change_request: edit.id }, actor: operator) }
      .to raise_error(Runs::Refused) { expect(_1.errors).to eq("change_request" => "doesn't remove the fleet agent") }
    %w[proposing waiting_for_approval failed rejected].each do |state|
      change.update_columns(state:)
      expect { Runs.start!(job_type: "fleet_retire", parameters: { tenant: "legacy/fleet", change_request: change.id }, actor: operator) }
        .to raise_error(Runs::Refused) { expect(_1.errors["change_request"]).to start_with("is #{state.humanize(capitalize: false)}, not applied") }
    end
    change.update_columns(state: "applied")
    expect(change.retire_fleet_host!(actor: operator)).to be(false) # one at a time
  end

  # FLEET-AGENT-SERVICE: the id lives on the instance, set by the services apply that installed the agent.
  it "copies the instance's host when the retire opens, not its request's" do
    ChangeRequest.create!(root: "legacy/fleet", title: "Request sandbox", state: "applied", files: [ sandbox ], merge_sha: "c" * 40, merged_at: 1.day.ago,
                          fleet_host_id: 412, **ChangeRequest.requested_by(operator))
    instance = Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, fleet_host_id: 512)
    retire = RetireRequest.new(instance:).submit!(actor: operator)
    expect(retire.fleet_host_id).to eq(512)
  end

  it "retires a Remove's host, and clears it on the instance once retired, so a reinstall pre-registers a new one" do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    instance = Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, fleet_host_id: 245, fleet_liveness: "online",
                                fleet_read_at: Time.current)
    removal = ChangeRequest.create!(root: "legacy/fleet", title: "Remove Fleet agent", kind: "services", state: "applied", fleet_host_id: 245,
                                    files: [ { "services" => { "name" => "sandbox", "services" => {}, "uninstall" => [ "fleet_agent" ] } } ], **ChangeRequest.requested_by(operator))
    expect(removal.retire_fleet_host!(actor: operator)).to be(true)
    retiring(245).to_return(json({ host: host(245, managed: true, state: "retired") }))
    described_class.perform_now(removal.reload.fleet_run_id)
    expect(removal.reload).to have_attributes(fleet_state: "retired")
    expect(instance.reload).to have_attributes(fleet_host_id: nil, fleet_liveness: nil, fleet_read_at: nil)
  end

  it "retires that host by its id, with its hostname" do
    stub = retiring(245).to_return(json({ host: host(245, managed: true, state: "retired") }))
    described_class.perform_now(run.id)
    expect(stub).to have_been_made.once
    expect(a_request(:get, %r{/hosts\?})).not_to have_been_made # never chosen by name
    expect(run.reload.state).to eq("succeeded")
    expect(change.reload).to have_attributes(state: "applied", fleet_state: "retired", fleet_host_id: 245, fleet_note: "Retired sandbox in Fleet Security (#245); its agent credential is revoked.")
    expect(lines.join).not_to include(credential)
  end

  # INSTANCE-RENAME: the console doesn't rename Fleet Security's host, so it still has the instance's first name, or the owner's.
  it "retires a renamed instance's host under the name Fleet Security has for it" do
    path = ->(name) { "tf-config/projects/fleet/instance_#{name}.tf" }
    ChangeRequest.new(root: "legacy/fleet", title: "Rename web-1 to sandbox", kind: "rename", state: "applied", renamed_from: "web-1", rename_step: "done", target_path: path.("sandbox"), files: [], **ChangeRequest.requested_by(operator)).save!(validate: false)
    stub_request(:get, "#{api}/hosts/245").to_return(json({ host: host(245, managed: true).merge(hostname: "web-1") }))
    stub = stub_request(:post, "#{api}/hosts/245/retire").with(body: { hostname: "web-1" }.to_json).to_return(json({ host: host(245, managed: true, state: "retired") }))
    described_class.perform_now(run.id)
    expect(stub).to have_been_made.once
    expect(change.reload).to have_attributes(fleet_state: "retired", fleet_note: "Retired web-1 in Fleet Security (#245); its agent credential is revoked.")
  end

  it "counts a host retired meanwhile as retired, and leaves one that isn't the console's any more, or was renamed, to the operator" do
    retiring(245).to_return(json({ error: { code: "host_retired" } }, status: 409))
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(fleet_state: "retired", fleet_note: "Fleet Security's host #245 for sandbox was retired already.")

    { "not_found" => [ 404, "isn't the console's to retire any more" ], "hostname_mismatch" => [ 422, "isn't named sandbox any more, so nothing was retired" ] }.each do |code, (status, note)|
      retiring(245).to_return(json({ error: { code: } }, status:))
      again
      expect(change.reload).to have_attributes(fleet_state: "by_hand", fleet_note: include(note))
      expect(change.fleet_retire_again?).to be(false) # the stored host isn't one the console may retire
    end
  end

  describe "without a host the console pre-registered" do
    let(:host_id) { nil }

    it "only looks the hostname up, to say what to retire by hand, and retires nothing by name" do
      hosts(host(900, managed: true), host(901, managed: false))
      described_class.perform_now(run.id)
      expect(a_request(:post, %r{/retire})).not_to have_been_made
      expect(change.reload).to have_attributes(fleet_state: "by_hand", fleet_note: include("Fleet Security has #900 and #901 with that hostname"))
    end

    it "warns, rather than reassures, when no host has the hostname" do
      hosts
      described_class.perform_now(run.id)
      expect(change.reload).to have_attributes(fleet_state: "absent",
                                               fleet_note: "Fleet Security has no host with the hostname sandbox. If its agent was enrolled under another name, retire that host in Fleet Security.")
      expect(change.fleet_retire_again?).to be(false)
    end
  end

  it "fails the Fleet Security part only, keeping the change applied, and offers to try again" do
    stub_request(:post, "#{api}/hosts/245/retire").to_timeout
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(change.reload).to have_attributes(state: "applied", fleet_state: "retire_failed", fleet_note: "Fleet Security couldn't be reached: fleet.example.lan didn't answer within 10 seconds")
    expect(change.fleet_retire_again?).to be(true)

    { [ 500, "internal_error" ] => "Fleet Security answered HTTP 500 (internal_error)", [ 401, "unauthorized" ] => "Fleet Security refused the console's service credential",
      [ 403, "scope_required" ] => "Replace keeps a credential's scopes" }.each do |(status, code), message|
      change.retire_fleet_host!(actor: operator, again: true)
      retiring(245).to_return(json({ error: { code: } }, status:))
      described_class.perform_now(change.reload.fleet_run_id)
      expect(change.reload).to have_attributes(state: "applied", fleet_state: "retire_failed", fleet_note: include(message))
    end

    change.retire_fleet_host!(actor: operator, again: true)
    retiring(245).to_return(json({ error: { code: "overloaded" } }, status: 503).merge(headers: { "Content-Type" => "application/json", "Retry-After" => "120" }))
    described_class.perform_now(change.reload.fleet_run_id)
    expect(change.reload.fleet_note).to eq("Fleet Security is busy (it asked to wait 120 seconds): try again")

    change.retire_fleet_host!(actor: operator, again: true)
    Integration.for("fleet_cmdb").update_columns(credential_box: "not a box".b)
    described_class.perform_now(change.reload.fleet_run_id)
    expect(change.reload.fleet_note).to eq("Fleet Security's saved credential can't be opened by this worker: save it again in Settings, Integrations")
  end

  # The reviewer's case (R107-B1): sandbox is retired, its Fleet Security step fails, sandbox is requested again and enrolls
  # as host #900; the old change's retry must never reach #900.
  it "never lets an old retire's retry reach the host of a VM requested again under the name" do
    stub_request(:post, "#{api}/hosts/245/retire").to_timeout
    described_class.perform_now(run.id)
    expect(change.reload.fleet_state).to eq("retire_failed")

    again = ChangeRequest.create!(root: "legacy/shadetree", title: "Request sandbox again", state: "waiting_for_approval", files: [ sandbox ], fleet_host_id: 900,
                                  **ChangeRequest.requested_by(operator))
    expect(change.fleet_retire_again?).to be(false)
    expect(change.retire_fleet_host!(actor: operator, again: true)).to be(false)
    again.update!(state: "applied", merge_sha: "d" * 40, merged_at: Time.current)
    Instance.create!(tenant: "legacy/shadetree", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true)
    expect(change.retire_fleet_host!(actor: operator, again: true)).to be(false)
    expect(Run.where(job_type: "fleet_retire").count).to eq(1)

    Instance.update_all(removed_at: Time.current) # gone again: the retry may go, and it names the old host alone
    expect(change.retire_fleet_host!(actor: operator, again: true)).to be(true)
    retiring(245).to_return(json({ host: host(245, managed: true, state: "retired") }))
    described_class.perform_now(change.reload.fleet_run_id)
    expect(change.reload.fleet_state).to eq("retired")
    expect(a_request(:post, "#{api}/hosts/900/retire")).not_to have_been_made
  end

  it "fails the Fleet Security part when the worker stops under it" do
    run.update_columns(state: "running", heartbeat_at: 5.minutes.ago)
    Runs.recover_interrupted!
    expect(change.reload).to have_attributes(state: "applied", fleet_state: "retire_failed", fleet_note: include("Interrupted"))
  end

  it "refuses to end anything but a retire, and keeps nothing for a change that moved on" do
    expect { change.fleet_done!("registered", "x") }.to raise_error(ArgumentError)
    retiring(245).to_return(json({ host: host(245, managed: true, state: "retired") }))
    change.update_columns(fleet_state: "retired")
    described_class.perform_now(run.id)
    expect(lines.last).to eq("Failed: the change moved on while Fleet Security answered")
  end
end
