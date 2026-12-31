require "rails_helper"

# Deleting a tenant (ACCESS-SEGMENTS part 5): what refuses it, and the step it takes from each state.
RSpec.describe TenantDeletion do
  let(:operator) { create(:operator) }
  let!(:tenant) { new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9") }

  def merged_tenants(step, state: "applied", entries: Tenant.file_entries, pr_number: nil)
    ChangeRequest.create!(root: "network", title: "x", kind: "tenant", state:, merge_sha: "d" * 40, merged_at: Time.current, pr_number:,
                          files: [ { "tenants" => { "tenant" => "fleet", "step" => step, "entries" => entries } } ], **ChangeRequest.requested_by(operator))
  end

  def access(name, state)
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "c" * 40, merged_at: Time.current,
                          files: [ { "access" => { "name" => name, "state" => state } } ], **ChangeRequest.requested_by(operator))
  end

  def deletion = described_class.new(tenant: tenant.reload)

  it "refuses while VMs, requests or access files use the tenant, another tenant is busy, or the tenants file or a run is" do
    merged_tenants("assign")
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, network: "tenant")
    expect(deletion.refusal).to eq("sandbox is in tenant fleet, or on the way there: retire it first.")
    Instance.update_all(network: "public")
    ChangeRequest.create!(root: "legacy/fleet", title: "Request stg", kind: "request", state: "waiting_for_approval",
                          files: [ { "write" => { "name" => "stg", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
                                                  "image_ovf" => "/rails/storage/images/d.ova" } } ], **ChangeRequest.requested_by(operator))
    expect(deletion.refusal).to start_with("stg is in tenant fleet, or on the way there")
    ChangeRequest.where(kind: "request").update_all(state: "rejected")

    exposure = { "web" => { "ports" => [ "443" ], "protocol" => "TCP" } }
    access("db", { "network" => "protected", "host" => "db-vm.hostilecity.net", "exposures" => exposure, "grants" => [ { "id" => "g000001", "exposure" => "web", "from" => "tenant", "source" => "fleet" } ], "egress" => [] })
    expect(deletion.refusal).to eq("The access file of db names tenant fleet: revoke grants from it, and retire its instances, first.")
    access("db", { "network" => "protected", "host" => "db-vm.hostilecity.net", "exposures" => exposure, "grants" => [], "egress" => [] })

    other = new_tenant!("shadetree", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "creating")
    expect(deletion.refusal).to eq("Tenant shadetree is being created: one tenant at a time.")
    other.update!(state: "deleting")
    expect(deletion.refusal).to eq("Tenant shadetree is being deleted: one tenant at a time.")
    other.update!(state: "ready")

    open = ChangeRequest.propose!(root: "network", kind: "tenant", title: "x", actor: operator,
                                  files: [ { "tenants" => { "tenant" => "shadetree", "step" => "assign", "entries" => Tenant.file_entries } } ])
    expect(deletion.refusal).to eq("Change ##{open.id} for the tenants file is still open: approve or reject it first.")
    open.update!(state: "failed", merge_sha: "e" * 40, merged_at: Time.current)
    expect(deletion.refusal).to eq("Change ##{open.id} for tenant shadetree is merged but not applied: Plan again or finish it first.")
    open.update!(state: "applied")

    run = Runs.start!(job_type: "tenant_unassign", parameters: { tenant: "fleet", step: "unassign" }, actor: operator)
    expect(deletion.refusal).to eq("A run is unassigning t_fleet now: wait for it to end.")
    run.update!(state: "cancelled")
    expect(deletion.refusal).to be_nil
  end

  # TENANT-CREATE: Write its root open, or merged and not applied, holds the deletion back; once ended it doesn't.
  it "names the volumes left in it, before it starts and once it began" do
    merged_tenants("assign")
    volume = ->(name, tenant = "fleet") { Volume.create!(tenant:, address: "vsphere_virtual_disk.web-old_#{name}", path: "volumes/web-old/#{name}.vmdk", name:, volumes_file: "web-old", observed_at: Time.current) }
    volume.call("other", "legacy/fleet")
    expect(deletion.refusal).to be_nil
    stats = volume.call("stats")
    expect(deletion.refusal).to eq("Volume stats from web-old is left in tenant fleet: delete it on Disks first.")
    refused = deletion
    expect(refused.submit!(actor: operator)).to be_nil
    expect(refused.errors[:base]).to eq([ refused.refusal ])
    expect(tenant.reload.state).to eq("ready")
    volume.call("logs")
    expect(deletion.refusal).to eq("Volumes logs from web-old and stats from web-old are left in tenant fleet: delete them on Disks first.")
    tenant.update!(state: "deleting")
    expect(deletion.waits).to eq([ "Can't go on deleting it yet", deletion.refusal ])
    Volume.where(tenant: "fleet").update_all(removed_at: Time.current)
    expect([ stats.reload.removed_at.present?, deletion.waits ]).to eq([ true, nil ])
  end

  it "looks up what stops it once, and again under the request lock" do
    new_tenant!("mail", state: "creating")
    looked = 0
    allow(ChangeRequest).to receive(:access_states).and_wrap_original { |original| (looked += 1) && original.call }
    asked = deletion
    expect([ asked.waits.first, asked.waits_for_other?, asked.other_goes_on?, asked.refusal ]).to eq([ "Waiting for tenant mail", true, true, "Tenant mail is being created: one tenant at a time." ])
    expect(looked).to eq(1)
    Tenant.find_by!(key: "mail").update!(state: "ready")
    asked.send(:reset_checks)
    expect(asked.refusal).to be_nil
  end

  it "refuses while its root is being written" do
    merged_tenants("assign")
    root = ChangeRequest.create!(root: "network", title: "Write tenant fleet's root", kind: "tenant", state: "waiting_for_approval", **ChangeRequest.requested_by(operator),
                                 files: Generated::TenantRoot::FILES.map { { "tenant_root" => { "tenant" => "fleet", "file" => _1, "bucket" => "b-ucket" } } })
    tenant.update!(root_change_request: root)
    expect(deletion.refusal).to eq("Change ##{root.id} is writing tenant fleet's root: approve or reject it first.")
    root.update!(state: "failed", merge_sha: "e" * 40, merged_at: Time.current)
    expect(deletion.refusal).to eq("Change ##{root.id} is writing tenant fleet's root: Plan again it and apply it first.")
    expect(tenant.reload.root_on_main?).to be(true) # merged: its files are on main, for the deletion's last change
    root.update!(state: "applied")
    expect(deletion.refusal).to be_nil
  end

  it "deletes a ready tenant by dropping its interface first" do
    merged_tenants("assign")
    change = deletion.submit!(actor: operator)
    expect(change).to have_attributes(tenant_step: "drop", root: "network", title: "Tenant fleet: remove its rules from opt9")
    expect(tenant.reload).to have_attributes(state: "deleting", delete_change_request: change, deletion_step: :drop)
  end

  it "cancels a tenant stuck in the fallback: its interface unassigned in case the owner made it, then its VLAN device and port group removed" do
    tenant.update!(state: "awaiting_assignment", interface_identifier: nil, note: "OPNsense refused")
    merged_tenants("create")
    run = deletion.submit!(actor: operator)
    expect(run).to have_attributes(job_type: "tenant_unassign", parameters: { "tenant" => "fleet", "step" => "unassign" })
    expect(tenant.reload).to have_attributes(state: "deleting", note: nil)
    tenant.unassigned!
    expect(tenant.deletion_step).to eq(:remove)
    change = Tenant.transaction { tenant.advance_deletion!(actor: operator) }
    expect(change).to have_attributes(tenant_step: "remove", title: "Delete tenant fleet: its VLAN device and port group")
  end

  it "clears a row whose change 1 stuck after its merge, superseding that change" do
    tenant.update!(state: "creating", interface_identifier: nil)
    stuck = merged_tenants("create", state: "failed")
    tenant.update!(change_request: stuck)
    expect(deletion.refusal).to be_nil
    expect(deletion.submit!(actor: operator)).to have_attributes(job_type: "tenant_unassign")
    expect(stuck.reload).to have_attributes(state: "superseded", pending?: false, plan_again?: false, failure: "Superseded by tenant fleet's deletion.")
    expect(AuditEvent.find_by!(action: Audit::Actions::CHANGE_SUPERSEDED).target_id).to eq(stuck.id)
  end

  it "refuses while its change 1 stopped around its merge, since GitHub may still merge it (review of #232)" do
    change = ChangeRequest.create!(root: "network", title: "x", kind: "tenant", state: "failed", pr_number: 7, approved_at: Time.current,
                                   files: [ { "tenants" => { "tenant" => "fleet", "step" => "create", "entries" => Tenant.file_entries } } ], **ChangeRequest.requested_by(operator))
    tenant.update!(state: "creating", interface_identifier: nil, change_request: change)
    expect(change.plan_again?).to be(true)
    expect(deletion.refusal).to eq("Change ##{change.id} stopped around its merge, so GitHub may still merge it: Plan again it first, to learn whether it was merged.")
  end

  it "clears a row main never held at once, closing its changes' pull requests" do
    rejected = ChangeRequest.create!(root: "network", title: "x", kind: "tenant", state: "rejected", pr_number: 7,
                                     files: [ { "tenants" => { "tenant" => "fleet", "step" => "create", "entries" => Tenant.file_entries } } ], **ChangeRequest.requested_by(operator))
    tenant.update!(state: "creating", change_request: rejected)
    expect(deletion.next_step).to eq(:clear)
    expect(deletion.submit!(actor: operator)).to eq(:cleared)
    expect(Tenant.exists?(key: "fleet")).to be(false)
    expect(Run.find_by!(job_type: "pull_close").parameters).to eq("change_request" => rejected.id)
    expect(AuditEvent.find_by!(action: Audit::Actions::TENANT_DELETED).target_label).to eq("Tenant fleet")
  end

  it "says why it refused under the lock, and won't advance a tenant that isn't deleting" do
    merged_tenants("assign")
    form = deletion
    allow(form).to receive(:refusal).and_return(nil, "Tenant shadetree is being created: one tenant at a time.")
    expect(form.submit!(actor: operator)).to be_nil
    expect(form.errors[:base]).to eq([ "Tenant shadetree is being created: one tenant at a time." ])
    expect(form.conflict_message).to start_with("Another tenant change was opened just now")
    expect { tenant.advance_deletion!(actor: operator) }.to raise_error(ArgumentError, "fleet isn't being deleted")
  end

  it "closes a released tenant change's pull request, and no other" do
    change = ChangeRequest.propose!(root: "network", kind: "tenant", title: "x", actor: operator,
                                    files: [ { "tenants" => { "tenant" => "fleet", "step" => "assign", "entries" => Tenant.file_entries } } ])
    expect(change.close_pull!(actor: operator)).to be_nil # still open
    change.update!(pr_number: 9, state: "waiting_for_approval")
    change.reject!(actor: operator)
    expect(Run.where(job_type: "pull_close").pluck(:parameters)).to eq([ { "change_request" => change.id } ])
    expect(merged_tenants("assign", pr_number: 10).close_pull!(actor: operator)).to be_nil # merged: left alone
  end
end
