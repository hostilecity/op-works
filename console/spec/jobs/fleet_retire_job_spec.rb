require "rails_helper"

# Retiring an applied retire's host in fleet-cmdb (ADR 0014, FR-2.3), against its operator API, stubbed. The VM is gone
# already: whatever happens here leaves the change applied.
RSpec.describe Runs::FleetRetireJob do
  let(:operator) { create(:operator) }
  let(:credential) { "svc_#{'a' * 20}.#{'s' * 43}" }
  let(:api) { "https://fleet.example.lan/api/operator/v1" }
  let(:change) do
    ChangeRequest.create!(project: "fleet", title: "Retire sandbox (fleet)", kind: "retire", state: "applied", files: [ { "delete" => "tf-config/projects/fleet/instance_sandbox.tf" } ],
                          **ChangeRequest.requested_by(operator))
  end
  let(:run) { change.reload.fleet_run }
  let(:find) { stub_request(:get, "#{api}/hosts?hostname=sandbox").with(headers: { "Authorization" => "Bearer #{credential}" }) }

  before do
    Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan" }, secret: credential, actor: operator) }
    change.retire_fleet_host!(actor: operator)
  end

  def json(body, status: 200) = { status:, body: body.to_json, headers: { "Content-Type" => "application/json" } }

  def host(id, managed:, state: "active") = { id:, name: "sandbox", hostname: "sandbox", enrollment_state: state, liveness: nil, agent_version: nil, first_seen_at: nil, last_seen_at: nil, tags: [], managed: }

  def hosts(*list) = find.to_return(json({ hosts: list, next_after: nil }))

  def retiring(id) = stub_request(:post, "#{api}/hosts/#{id}/retire").with(body: { hostname: "sandbox" }.to_json)

  def lines = run.reload.log_lines.pluck(:text)

  it "is a catalog job for an applied retire only" do
    expect(change.reload).to have_attributes(fleet_state: "retiring")
    expect(run).to have_attributes(job_type: "fleet_retire", parameters: { "project" => "fleet", "change_request" => change.id })
    request = ChangeRequest.create!(project: "fleet", title: "R", state: "applied",
                                    files: [ { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "x", "image_ovf" => "/rails/storage/images/d.ova" } } ],
                                    **ChangeRequest.requested_by(operator))
    expect { Runs.start!(job_type: "fleet_retire", parameters: { project: "fleet", change_request: request.id }, actor: operator) }
      .to raise_error(Runs::Refused) { expect(_1.errors).to eq("change_request" => "is a request, not a retire") }
    expect(change.retire_fleet_host!(actor: operator)).to be(false) # one at a time
  end

  it "retires the host the console pre-registered, with its hostname" do
    hosts(host(245, managed: true))
    stub = retiring(245).to_return(json({ host: host(245, managed: true, state: "retired") }))
    described_class.perform_now(run.id)
    expect(stub).to have_been_made.once
    expect(run.reload.state).to eq("succeeded")
    expect(change.reload).to have_attributes(state: "applied", fleet_state: "retired", fleet_host_id: 245, fleet_note: "Retired sandbox in fleet-cmdb (#245); its agent credential is revoked.")
    expect(lines.join).not_to include(credential)
  end

  it "counts a host retired meanwhile as retired" do
    hosts(host(245, managed: true))
    retiring(245).to_return(json({ error: { code: "host_retired" } }, status: 409))
    described_class.perform_now(run.id)
    expect(change.reload.fleet_state).to eq("retired")
  end

  it "leaves a host the console didn't pre-register to the operator, and says when there is none" do
    hosts(host(245, managed: false))
    described_class.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
    expect(change.reload).to have_attributes(fleet_state: "by_hand", fleet_host_id: 245, fleet_note: include("wasn't pre-registered by the console"))
    expect(a_request(:post, %r{/retire})).not_to have_been_made
    expect(change.fleet_retire?).to be(true) # Check fleet-cmdb again

    change.retire_fleet_host!(actor: operator)
    hosts
    described_class.perform_now(change.reload.fleet_run_id)
    expect(change.reload).to have_attributes(fleet_state: "absent", fleet_note: "fleet-cmdb has no host named sandbox: there is nothing to retire there.")
    expect(change.fleet_retire?).to be(false)
  end

  it "leaves it to the operator when fleet-cmdb says it isn't the console's (404)" do
    hosts(host(245, managed: true))
    retiring(245).to_return(json({ error: { code: "not_found" } }, status: 404))
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(fleet_state: "by_hand", fleet_host_id: 245)
  end

  it "fails the fleet-cmdb part only, keeping the change applied, and offers to try again" do
    find.to_timeout
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(change.reload).to have_attributes(state: "applied", fleet_state: "retire_failed", fleet_note: "fleet-cmdb couldn't be reached: fleet.example.lan didn't answer within 10 seconds")
    expect(change.fleet_retire?).to be(true)

    { [ 422, "hostname_mismatch" ] => "isn't named sandbox any more: nothing was retired", [ 500, "internal_error" ] => "fleet-cmdb answered HTTP 500 (internal_error)",
      [ 401, "unauthorized" ] => "fleet-cmdb refused the console's service credential" }.each do |(status, code), message|
      change.retire_fleet_host!(actor: operator)
      hosts(host(245, managed: true))
      retiring(245).to_return(json({ error: { code: } }, status:))
      described_class.perform_now(change.reload.fleet_run_id)
      expect(change.reload).to have_attributes(state: "applied", fleet_state: "retire_failed", fleet_note: include(message))
    end

    change.retire_fleet_host!(actor: operator)
    find.to_return(json({ error: { code: "scope_required" } }, status: 403))
    described_class.perform_now(change.reload.fleet_run_id)
    expect(change.reload.fleet_note).to include("lacks the scope this needs")
  end

  it "fails the fleet-cmdb part when the worker stops under it" do
    run.update_columns(state: "running", heartbeat_at: 5.minutes.ago)
    Runs.recover_interrupted!
    expect(change.reload).to have_attributes(state: "applied", fleet_state: "retire_failed", fleet_note: include("Interrupted"))
  end

  it "refuses to end anything but a retire, and keeps nothing for a change that moved on" do
    expect { change.fleet_done!("registered", "x") }.to raise_error(ArgumentError)
    hosts
    change.update_columns(fleet_state: "retired")
    described_class.perform_now(run.id)
    expect(lines.last).to eq("Failed: the change moved on while fleet-cmdb answered")
    expect(change.reload.fleet_state).to eq("retired")
  end
end
