require "rails_helper"

# Deleting an emptied legacy tenant (LEGACY-TENANT-DELETE, ADR 0023 point 3): each refusal, first that applies, the
# change it opens, and Check again.
RSpec.describe LegacyTenantDeletion do
  let(:operator) { create(:operator) }
  let(:tenant) { Tenant.find_by!(key: "legacy/homealert") }
  let(:check_run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/homealert" }, root: "legacy/homealert", state: "succeeded", summary: "No changes.", **Run.starter_columns(Audit::SYSTEM)) }

  def deletion(change: nil) = described_class.new(tenant: tenant.reload, change:)

  # As a worker plan of an empty root leaves it.
  def checked!(resources: 0, files: %w[backend.tf providers.tf variables.tf], groups: [], at: Time.current)
    tenant.update!(root_resources: resources, root_checked_at: at, root_check_run: check_run, root_files: files, root_port_groups: groups)
  end

  def vm(name) = Instance.create!(tenant: "legacy/homealert", name:, address: "module.#{name}", in_git: true, in_state: true)

  # Saved without the file checks, which ChangeRequest's own specs cover: only the rows the refusals read.
  def change(kind:, root: "legacy/homealert", state: "waiting_for_approval", target_path: nil, **attributes)
    ChangeRequest.new(root:, title: "#{kind} change", kind:, state:, files: [ {} ], **ChangeRequest.requested_by(operator), **attributes).tap do |c|
      c.target_path = target_path
      c.save!(validate: false)
    end
  end

  def access(name, state)
    change(kind: "access", root: "network", state: "applied", merge_sha: "c" * 40, merged_at: Time.current, target_path: Generated::AccessFile.path_for(name))
      .tap { _1.update_columns(files: [ { "access" => { "name" => name, "state" => state } } ]) }
  end

  before { checked! }

  it "is offered on a current legacy tenant's page only, and refuses a deleted or a new tenant" do
    expect(deletion).to be_offered
    tenant.update!(deleted_at: Time.current)
    expect(deletion).not_to be_offered
    expect(deletion.refusal).to eq("homealert (Legacy) is deleted already.")
    web = new_tenant!("web")
    expect(described_class.new(tenant: web)).not_to be_offered
    expect(described_class.new(tenant: web).refusal).to eq("Only a legacy tenant's root is deleted this way: web is a new tenant.")
  end

  it "refuses while a VM is in it, or a request or a move is on its way in or out" do
    vm("security")
    expect(deletion.refusal).to eq("homealert (Legacy) still has security: move or retire it first.")
    vm("camera")
    expect(deletion.refusal).to eq("homealert (Legacy) still has camera and security: move or retire them first.")
    move = change(kind: "move", root: "web", source_root: "legacy/homealert", target_path: "tf-config/tenants/web/instance_security.tf")
    expect(deletion.refusal).to eq("homealert (Legacy) still has camera, and security's move (##{move.id}) isn't done: move or retire them first.")
    Instance.where(name: "camera").delete_all
    expect(deletion.refusal).to eq("Security's move (##{move.id}) out of homealert (Legacy) isn't done: finish it first.")
    other = change(kind: "move", root: "web", source_root: "legacy/homealert", target_path: "tf-config/tenants/web/instance_camera.tf")
    expect(deletion.refusal).to eq("Security's move (##{move.id}) and camera's move (##{other.id}) out of homealert (Legacy) aren't done: finish them first.")
    ChangeRequest.update_all(state: "rejected")
    Instance.delete_all
    change(kind: "request", target_path: "tf-config/projects/homealert/instance_doorbell.tf")
    expect(deletion.refusal).to eq("homealert (Legacy) still has doorbell: move or retire it first.")
  end

  it "refuses while a change is pending on its root, a move holds it, or a run other than a plan uses it" do
    tidy = change(kind: "tidy", root: "web", source_root: "legacy/homealert", target_path: "tf-config/tenants/web/import_security.tf")
    expect(deletion.refusal).to eq("Change ##{tidy.id} (tidy change) is still pending on its root: approve, reject or finish it first.")
    tidy.update_columns(state: "applied")
    own = change(kind: "tenant_root", target_path: "tf-config/projects/homealert")
    expect(deletion.refusal).to eq("Change ##{own.id} (tenant_root change) is deleting it already: approve or reject it from its page.")
    expect(deletion(change: own).refusal).to be_nil # its own change, checked again at approval
    own.update_columns(state: "rejected")

    move = change(kind: "move", root: "web", source_root: "legacy/shadetree", state: "applied", target_path: "tf-config/tenants/web/instance_shadetree.tf")
    RootHold.take!(move, [ "legacy/homealert" ])
    expect(deletion.refusal).to eq("Tenant homealert (Legacy) is held by move ##{move.id} (shadetree): resume or finish it first.")
    RootHold.delete_all

    Run.create!(job_type: "plan", parameters: { "root" => "legacy/homealert" }, root: "legacy/homealert", state: "running", **Run.starter_columns(Audit::SYSTEM))
    expect(deletion.refusal).to be_nil # a plan only reads
    apply = Run.create!(job_type: "apply", parameters: { "root" => "legacy/homealert", "change_request" => own.id }, root: "legacy/homealert", state: "running",
                        **Run.starter_columns(Audit::SYSTEM))
    expect(deletion.refusal).to eq("Run ##{apply.id} (Apply ##{apply.id} · homealert (Legacy)) is using its root: wait for it to end.")
    expect(deletion(change: own).refusal).to be_nil # its own apply
  end

  it "refuses while an access file of one of its VMs is on main or open, or main records services or a backup policy in its root" do
    # A VM retired from it whose access file's removal isn't applied yet: its row is the tenant's, removed.
    Instance.create!(tenant: "legacy/homealert", name: "security", address: "module.security", in_git: false, in_state: false, removed_at: Time.current)
    access("security", { "network" => "protected", "host" => "security-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => [] })
    expect(deletion.refusal).to eq("The access file of security is still on main or open: retire that instance fully, or revoke the access, first.")
    Instance.create!(tenant: "legacy/homealert", name: "cam", address: "module.cam", in_git: false, in_state: false, removed_at: Time.current)
    access("cam", { "network" => "protected", "host" => "cam-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => [] })
    access("web1", { "network" => "tenant", "tenant" => "web", "host" => "web1-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => [] }) # another tenant's VM
    expect(deletion.refusal).to eq("The access files of cam and security are still on main or open: retire those instances fully, or revoke the access, first.")
    ChangeRequest.where(kind: "access").delete_all
    Instance.delete_all

    InstanceService.create!(tenant: "legacy/homealert", name: "security", state: "generated", services: { "docker" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
    expect(deletion.refusal).to eq("Main still has services files for security in homealert (Legacy)'s root: retire or move it first.")
    InstanceService.create!(tenant: "legacy/homealert", name: "db", state: "generated", services: { "backup_agent" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
    expect(deletion.refusal).to eq("Main still has a backup policy for db in homealert (Legacy)'s root: retire or move it first.")
    InstanceService.where(name: "db").delete_all
    InstanceService.create!(tenant: "legacy/homealert", name: "cam", state: "none", services: {}, commit_sha: "a" * 40, synced_at: Time.current)
    expect(deletion.refusal).to eq("Main still has services files for cam and security in homealert (Legacy)'s root: retire or move them first.")
  end

  it "refuses the console's own tenant while config/console.yml names it" do
    console_vm_in!
    platform = Tenant.find_by!(key: "legacy/platform")
    platform.update!(root_resources: 0, root_checked_at: Time.current, root_check_run: check_run, root_files: %w[backend.tf], root_port_groups: [])
    expect(described_class.new(tenant: platform).refusal)
      .to eq("platform (Legacy) holds the console's own instance, console: it moves out by hand (CONSOLE-MOVE-RUNBOOK), and config/console.yml's console_vm then names its new tenant.")
  end

  it "refuses until a plan has read its root since its last change, with an empty state, no changes and no VM files or port groups" do
    tenant.update!(root_checked_at: nil)
    expect(deletion.refusal).to eq("Its root hasn't been read for this card yet: Check again runs a plan that reads its state.")
    checked!(at: 1.hour.ago)
    merged = change(kind: "retire", state: "applied", merge_sha: "d" * 40, merged_at: 5.minutes.ago, target_path: "tf-config/projects/homealert/instance_security.tf")
    expect(deletion.refusal).to eq("Change ##{merged.id} was merged after plan ##{check_run.id} read its root: Check again.")
    checked!(resources: 1)
    expect(deletion.refusal).to eq("Its state held 1 managed resource when plan ##{check_run.id} read it: retire or move them out, then Check again.")
    checked!(resources: 3)
    expect(deletion.refusal).to start_with("Its state held 3 managed resources")
    checked!
    check_run.update!(summary: "0 to add, 1 to change, 0 to destroy.")
    expect(deletion.refusal).to eq(%(Its last plan (##{check_run.id}) showed "0 to add, 1 to change, 0 to destroy.", not "No changes.": apply main or fix its root by hand, then Check again.))
    check_run.update!(summary: "No changes.")
    checked!(files: %w[backend.tf instance_security.tf removed_cam.tf])
    expect(deletion.refusal).to eq("Its folder still held instance_security.tf and removed_cam.tf on main when plan ##{check_run.id} read it: Check again once they are gone.")
    checked!(files: %w[import_cam.tf])
    expect(deletion.refusal).to end_with("Check again once it is gone.")
    checked!(groups: %w[homealert])
    expect(deletion.refusal).to eq(%(Its providers.tf still passes tenant homealert's port group (var.tenants["homealert"]): remove that line in a reviewed hand edit first, then Check again.))
    checked!
    expect(deletion.refusal).to be_nil
    expect(deletion.check_run).to eq(check_run)
  end

  it "opens one tenant_root change for its root, under the request lock, and records the deletion" do
    change = deletion.submit!(actor: operator)
    expect(change).to have_attributes(kind: "tenant_root", root: "legacy/homealert", title: "Delete legacy tenant homealert and its root", state: "proposing",
                                      files: [ { "tenant_root" => { "tenant" => "legacy/homealert", "step" => "delete" } } ], paths: [ "tf-config/projects/homealert" ],
                                      target_path: "tf-config/projects/homealert")
    expect(Run.where(job_type: "propose").sole.parameters).to eq("root" => "legacy/homealert", "change_request" => change.id)
    expect(tenant.reload.delete_change_request).to eq(change)
    expect(deletion.pending).to eq(change)
    expect(AuditEvent.where(action: Audit::Actions::TENANT_DELETING).sole.changeset).to eq("change_request" => change.id)
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).sole.changeset).to include("root_files" => %w[backend.tf providers.tf variables.tf])

    again = deletion
    expect(again.submit!(actor: operator)).to be_nil
    expect(again.errors[:base]).to eq([ "Change ##{change.id} (Delete legacy tenant homealert and its root) is deleting it already: approve or reject it from its page." ])
    expect(again.conflict_message).to eq("Another change for homealert (Legacy)'s root was opened just now: open it from its Activity tab.")
    change.update_columns(state: "rejected")
    expect(deletion.pending).to be_nil
  end

  it "checks again with a plan of its root, unless one is queued or running" do
    run = deletion.check!(actor: operator)
    expect(run).to have_attributes(job_type: "plan", root: "legacy/homealert", parameters: { "root" => "legacy/homealert" })
    expect(deletion.check!(actor: operator)).to be_nil
  end
end
