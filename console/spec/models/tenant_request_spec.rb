require "rails_helper"

# Create tenant (ACCESS-SEGMENTS, ADR 0021 section 5): allocation and change 1 together, under the request lock.
RSpec.describe TenantRequest do
  let(:operator) { create(:operator) }

  def submit(project: "fleet", posture: "protected") = (form = described_class.new(project:, posture:)).submit!(actor: operator).then { [ _1, form ] }

  it "allocates the posture's next VLAN and /28 and proposes change 1 with the tenants file, both roots to plan" do
    change, = submit
    tenant = Tenant.find_by!(project: "fleet")
    expect(tenant).to have_attributes(posture: "protected", vlan_id: 2701, cidr: "10.27.192.0/28", state: "creating", change_request: change)
    expect(change).to have_attributes(project: "network", kind: "tenant", title: "Create tenant fleet (protected)", state: "proposing", tenant_project: "fleet", tenant_step: "create",
                                      roots: %w[host network], target_path: "tf-config/generated/tenants.tfvars", paths: [ "tf-config/generated/tenants.tfvars" ])
    expect(change.files.first.dig("tenants", "entries")).to eq([ { "project" => "fleet", "name" => "t_fleet", "posture" => "protected", "vlan" => 2701, "subnet" => "10.27.192.0/28",
                                                                    "gateway" => "10.27.192.1", "pool" => %w[10.27.192.2 10.27.192.14], "parent" => "igb1", "vswitch" => "vSwitch0", "interface" => nil } ])
    expect(change.file_operations.sole.last.content).to include(%(tenants = {\n  "fleet" = {\n    name    = "t_fleet"))
    expect(Run.find_by!(job_type: "propose").parameters).to eq("project" => "network", "change_request" => change.id)
    expect(AuditEvent.find_by!(action: Audit::Actions::CHANGE_PROPOSED).changeset).to include("tenant" => "fleet", "posture" => "protected", "vlan" => 2701, "subnet" => "10.27.192.0/28")
  end

  it "creates one tenant at a time, and only for a project in config/console.yml without one" do
    submit
    _, busy = submit(project: "shadetree")
    expect(busy.errors.full_messages).to eq([ "Tenant fleet is still being created: create one tenant at a time." ])
    Tenant.find_by!(project: "fleet").update!(state: "deleting")
    expect(described_class.refusal).to eq("Tenant fleet is being deleted: create one once it's gone.")
    Tenant.find_by!(project: "fleet").update!(state: "ready")
    expect(described_class.refusal).to match(/\AChange #\d+ for the tenants file is still open\.\z/)
    ChangeRequest.update_all(state: "applied")
    expect(described_class.refusal).to be_nil
    expect(described_class.projects).not_to include("fleet")
    expect(submit.last.errors.full_messages).to eq([ "Project has a tenant already" ])
    expect(submit(project: "nope").last.errors.full_messages).to eq([ "Project isn't a project in config/console.yml" ])
    expect(submit(project: "shadetree", posture: "secret").last.errors.full_messages).to eq([ "Posture must be public, protected, or private" ])
    expect(Tenant.count).to eq(1)
  end

  it "says why when the posture is used up, holding nothing" do
    allow(Tenants).to receive(:posture_for).and_call_original
    allow(Tenants).to receive(:posture_for).with("public").and_return(Tenants.posture_for("public").with(vlans: 2801..2801))
    Tenant.create!(project: "shadetree", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "ready")
    change, form = submit(posture: "public")
    expect(change).to be_nil
    expect(form.errors.full_messages).to eq([ "Every public VLAN ID (2801-2801) is taken." ])
    expect(Tenant.exists?(project: "fleet")).to be(false)
    expect(ChangeRequest.count).to eq(0)
  end

  it "says another tenant change took the file when the database refuses a second one" do
    allow(ChangeRequest).to receive(:propose!).and_raise(ActiveRecord::RecordNotUnique)
    change, form = submit
    expect(change).to be_nil
    expect(form.errors.full_messages).to eq([ "Another tenant change was opened just now: open it from Activity, or try again." ])
    expect(Tenant.count).to eq(0)
  end

  describe "a tenant change's validations" do
    let(:entry) { { "project" => "fleet", "name" => "t_fleet", "posture" => "protected", "vlan" => 2701, "subnet" => "10.27.192.0/28", "gateway" => "10.27.192.1",
                    "pool" => %w[10.27.192.2 10.27.192.14], "parent" => "igb1", "vswitch" => "vSwitch0" } }

    def change(files, project: "network") = ChangeRequest.new(project:, title: "x", kind: "tenant", files:).tap(&:validate)

    it "is the network project's, with one tenants file naming its tenant and step" do
      expect(change([ { "tenants" => { "project" => "fleet", "step" => "create", "entries" => [ entry ] } } ]).errors).to be_empty
      expect(change([ { "tenants" => { "project" => "fleet", "step" => "create", "entries" => [ entry ] } } ], project: "fleet").errors[:project]).to be_present
      expect(change([ { "tenants" => { "project" => "fleet", "step" => "move", "entries" => [ entry ] } } ]).errors[:files]).to eq([ "must say which step of a tenant's creation or deletion this is" ])
      expect(change([ { "tenants" => { "project" => "shadetree", "step" => "assign", "entries" => [ entry ] } } ]).errors[:files]).to eq([ "must hold the tenant it's for" ])
      expect(change([ { "agent_version" => "0.2.0" } ]).errors[:files]).to eq([ "must be one tenants file for a tenant" ])
      expect(change([ { "tenants" => { "project" => "fleet", "step" => "create", "entries" => [ entry.merge("interface" => "lan") ] } } ]).errors[:files]).to eq([ "aren't generated files (ArgumentError)" ])
      expect(ChangeRequest.new(kind: "access", files: [ { "delete" => "x" } ]).then { [ _1.tenant_project, _1.tenant_step, _1.roots ] }).to eq([ nil, nil, [ nil ] ])
    end

    it "drops a tenant's interface, then removes it, the network project before the host root (part 5)" do
      drop = change([ { "tenants" => { "project" => "fleet", "step" => "drop", "entries" => [ entry ] } } ])
      expect(drop).to have_attributes(errors: be_empty, roots: [ "network" ])
      expect(change([ { "tenants" => { "project" => "fleet", "step" => "drop", "entries" => [ entry.merge("interface" => "opt9") ] } } ]).errors[:files])
        .to eq([ "must leave out the interface of the tenant it drops" ])
      remove = change([ { "tenants" => { "project" => "fleet", "step" => "remove", "entries" => [] } } ])
      expect(remove).to have_attributes(errors: be_empty, roots: %w[network host])
      expect(change([ { "tenants" => { "project" => "fleet", "step" => "remove", "entries" => [ entry ] } } ]).errors[:files]).to eq([ "must leave out the tenant it removes" ])
    end
  end
end
