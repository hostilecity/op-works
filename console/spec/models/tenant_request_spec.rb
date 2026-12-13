require "rails_helper"

# Create tenant (ACCESS-SEGMENTS, ADR 0021 section 5, ADR 0023 point 3): a name and a posture, allocation and change 1
# together, under the request lock.
RSpec.describe TenantRequest do
  let(:operator) { create(:operator) }

  def submit(name: "web", posture: "protected") = (form = described_class.new(name:, posture:)).submit!(actor: operator).then { [ _1, form ] }

  it "allocates the posture's next VLAN and /28 and proposes change 1 with the tenants file, both roots to plan" do
    change, = submit
    tenant = Tenant.find_by!(key: "web")
    expect(tenant).to have_attributes(name: "web", legacy: false, root: "tf-config/tenants/web", root_written: false, posture: "protected", vlan_id: 2701, cidr: "10.27.192.0/28", state: "creating", change_request: change)
    expect(change).to have_attributes(root: "network", kind: "tenant", title: "Create tenant web (protected)", state: "proposing", tenant_key: "web", tenant_step: "create",
                                      roots: %w[host network], target_path: "tf-config/generated/tenants.tfvars", paths: [ "tf-config/generated/tenants.tfvars" ])
    expect(change.files.first.dig("tenants", "entries")).to eq([ { "tenant" => "web", "name" => "t_web", "posture" => "protected", "vlan" => 2701, "subnet" => "10.27.192.0/28",
                                                                    "gateway" => "10.27.192.1", "pool" => %w[10.27.192.2 10.27.192.14], "parent" => "igb1", "vswitch" => "vSwitch0", "interface" => nil } ])
    expect(change.file_operations.sole.last.content).to include(%(tenants = {\n  "web" = {\n    name    = "t_web"))
    expect(Run.find_by!(job_type: "propose").parameters).to eq("root" => "network", "change_request" => change.id)
    expect(AuditEvent.find_by!(action: Audit::Actions::CHANGE_PROPOSED).changeset).to include("tenant" => "web", "posture" => "protected", "vlan" => 2701, "subnet" => "10.27.192.0/28")
  end

  it "creates one tenant at a time, refusing a bad, reserved or taken name, and a legacy tenant's until TENANT-CREATE" do
    submit
    _, busy = submit(name: "ci")
    expect(busy.errors.full_messages).to eq([ "Tenant web is still being created: create one tenant at a time." ])
    Tenant.find_by!(key: "web").update!(state: "deleting")
    expect(described_class.refusal).to eq("Tenant web is being deleted: create one once it's gone.")
    Tenant.find_by!(key: "web").update!(state: "ready")
    expect(described_class.refusal).to match(/\AChange #\d+ for the tenants file is still open\.\z/)
    ChangeRequest.update_all(state: "applied")
    expect(described_class.refusal).to be_nil
    expect(submit.last.errors.full_messages).to eq([ "Name is already a tenant's" ])
    expect(submit(name: "Nope").last.errors.full_messages).to eq([ "Name must be 1 to 24 lower-case letters, digits and hyphens, starting with a letter" ])
    expect(submit(name: "a" * 25).last.errors.full_messages).to eq([ "Name must be 1 to 24 lower-case letters, digits and hyphens, starting with a letter" ])
    %w[legacy network host new legacy-fleet].each { expect(submit(name: _1).last.errors.full_messages).to eq([ "Name is reserved" ]) }
    expect(submit(name: "fleet").last.errors.full_messages).to eq([ "Name is a legacy tenant's, whose root still passes a tenant of that name its port group: it can be taken once TENANT-CREATE lands" ])
    expect(submit(name: "ci", posture: "secret").last.errors.full_messages).to eq([ "Posture must be public, protected, or private" ])
    expect(Tenant.networked.count).to eq(1)
  end

  it "says why when the posture is used up, holding nothing" do
    allow(Tenants).to receive(:posture_for).and_call_original
    allow(Tenants).to receive(:posture_for).with("public").and_return(Tenants.posture_for("public").with(vlans: 2801..2801))
    new_tenant!("ci", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28")
    change, form = submit(posture: "public")
    expect(change).to be_nil
    expect(form.errors.full_messages).to eq([ "Every public VLAN ID (2801-2801) is taken." ])
    expect(Tenant.exists?(key: "web")).to be(false)
    expect(ChangeRequest.count).to eq(0)
  end

  it "says another tenant change took the file when the database refuses a second one" do
    allow(ChangeRequest).to receive(:propose!).and_raise(ActiveRecord::RecordNotUnique)
    change, form = submit
    expect(change).to be_nil
    expect(form.errors.full_messages).to eq([ "Another tenant change was opened just now: open it from Activity, or try again." ])
    expect(Tenant.networked.count).to eq(0)
  end

  describe "a tenant change's validations" do
    let(:entry) { { "tenant" => "fleet", "name" => "t_fleet", "posture" => "protected", "vlan" => 2701, "subnet" => "10.27.192.0/28", "gateway" => "10.27.192.1",
                    "pool" => %w[10.27.192.2 10.27.192.14], "parent" => "igb1", "vswitch" => "vSwitch0" } }

    def change(files, root: "network") = ChangeRequest.new(root:, title: "x", kind: "tenant", files:).tap(&:validate)

    it "is the network project's, with one tenants file naming its tenant and step" do
      expect(change([ { "tenants" => { "tenant" => "fleet", "step" => "create", "entries" => [ entry ] } } ]).errors).to be_empty
      expect(change([ { "tenants" => { "tenant" => "fleet", "step" => "create", "entries" => [ entry ] } } ], root: "fleet").errors[:root]).to be_present
      expect(change([ { "tenants" => { "tenant" => "fleet", "step" => "move", "entries" => [ entry ] } } ]).errors[:files]).to eq([ "must say which step of a tenant's creation or deletion this is" ])
      expect(change([ { "tenants" => { "tenant" => "shadetree", "step" => "assign", "entries" => [ entry ] } } ]).errors[:files]).to eq([ "must hold the tenant it's for" ])
      expect(change([ { "agent_version" => "0.2.0" } ]).errors[:files]).to eq([ "must be one tenants file for a tenant" ])
      expect(change([ { "tenants" => { "tenant" => "fleet", "step" => "create", "entries" => [ entry.merge("interface" => "lan") ] } } ]).errors[:files]).to eq([ "aren't generated files (ArgumentError)" ])
      expect(ChangeRequest.new(kind: "access", files: [ { "delete" => "x" } ]).then { [ _1.tenant_key, _1.tenant_step, _1.roots ] }).to eq([ nil, nil, [ nil ] ])
    end

    it "drops a tenant's interface, then removes it, the network project before the host root (part 5)" do
      drop = change([ { "tenants" => { "tenant" => "fleet", "step" => "drop", "entries" => [ entry ] } } ])
      expect(drop).to have_attributes(errors: be_empty, roots: [ "network" ])
      expect(change([ { "tenants" => { "tenant" => "fleet", "step" => "drop", "entries" => [ entry.merge("interface" => "opt9") ] } } ]).errors[:files])
        .to eq([ "must leave out the interface of the tenant it drops" ])
      remove = change([ { "tenants" => { "tenant" => "fleet", "step" => "remove", "entries" => [] } } ])
      expect(remove).to have_attributes(errors: be_empty, roots: %w[network host])
      expect(change([ { "tenants" => { "tenant" => "fleet", "step" => "remove", "entries" => [ entry ] } } ]).errors[:files]).to eq([ "must leave out the tenant it removes" ])
    end
  end
end
