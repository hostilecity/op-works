require "rails_helper"

# Create tenant (ACCESS-SEGMENTS, TENANT-CREATE, ADR 0021 section 5, ADR 0023 point 3): a name and a posture, allocation
# and change 1 together, under the request lock. Change 1 writes the tenants file and the tenant's own root.
RSpec.describe TenantRequest do
  let(:operator) { create(:operator) }

  before { state_bucket!(actor: operator) }

  def submit(name: "web", postures: %w[protected]) = (form = described_class.new(name:, postures:)).submit!(actor: operator).then { [ _1, form ] }

  def name_error(name) = submit(name:).last.errors[:name]

  it "allocates the posture's next VLAN and /28 and proposes change 1 with the tenants file and the new root, three roots to plan, its own first" do
    change, = submit
    tenant = Tenant.find_by!(key: "web")
    expect(tenant).to have_attributes(name: "web", legacy: false, root: "tf-config/tenants/web", root_written: false, posture: "protected", vlan_id: 2701, cidr: "10.27.192.0/28", state: "creating", change_request: change)
    expect(change).to have_attributes(root: "network", kind: "tenant", title: "Create tenant web (protected)", state: "proposing", tenant_key: "web", tenant_step: "create", writes_root?: true,
                                      roots: %w[web host network], target_path: "tf-config/generated/tenants.tfvars",
                                      paths: %w[tf-config/generated/tenants.tfvars tf-config/tenants/web/backend.tf tf-config/tenants/web/providers.tf tf-config/tenants/web/variables.tf
                                               tf-config/tenants/web/.terraform.lock.hcl])
    expect(change.files.first.dig("tenants", "entries")).to eq([ { "key" => "web/protected", "tenant" => "web", "name" => "t_web_protected", "alias" => tenant.rail.alias_name, "posture" => "protected", "vlan" => 2701, "subnet" => "10.27.192.0/28",
                                                                    "gateway" => "10.27.192.1", "pool" => %w[10.27.192.2 10.27.192.14], "parent" => "igb1", "vswitch" => "vSwitch0", "interface" => nil } ])
    expect(change.files.drop(1)).to eq(%w[backend.tf providers.tf variables.tf .terraform.lock.hcl].map { { "tenant_root" => { "tenant" => "web", "file" => _1, "bucket" => "tf-state-example", **(_1 == "providers.tf" ? { "rails" => %w[protected] } : {}) } } })
    tenants, backend = change.file_operations.first(2).map(&:last)
    expect(tenants.content).to include(%(tenants = {\n  "web/protected" = {\n    tenant  = "web"\n    name    = "t_web_protected"))
    expect(backend.content).to include(%(bucket = "tf-state-example"\n    prefix = "tenants/web"))
    expect(Run.find_by!(job_type: "propose").parameters).to eq("root" => "network", "change_request" => change.id)
    expect(AuditEvent.find_by!(action: Audit::Actions::CHANGE_PROPOSED).changeset).to include("tenant" => "web", "posture" => "protected", "vlan" => 2701, "subnet" => "10.27.192.0/28",
                                                                                                "root" => "tf-config/tenants/web")
  end

  it "creates a new fleet beside the legacy fleet: two tenants, and only the new one has a network" do
    form = described_class.new(name: "fleet", postures: %w[protected])
    expect(form.legacy_namesake).to eq(Tenant.find_by!(key: "legacy/fleet"))
    expect(described_class.new(name: "web").legacy_namesake).to be_nil
    expect(described_class.new.legacy_namesake).to be_nil
    change = form.submit!(actor: operator)
    expect(change).to have_attributes(tenant_key: "fleet", roots: %w[fleet host network], paths: include("tf-config/tenants/fleet/backend.tf"))
    expect(Tenant.where(name: "fleet").order(:legacy).map { [ _1.key, _1.root, _1.vlan_id ] })
      .to eq([ [ "fleet", "tf-config/tenants/fleet", 2701 ], [ "legacy/fleet", "tf-config/projects/fleet", nil ] ])
    expect(change.file_operations.first.last.entries.map { _1[:tenant] }).to eq([ "fleet" ]) # the tenants file holds new tenants only
  end

  it "creates one tenant at a time, refusing a bad, reserved or taken name under its field, and a posture that isn't one" do
    submit
    _, busy = submit(name: "ci")
    expect(busy.errors[:base]).to eq([ "Tenant web is still being created: create one tenant at a time." ])
    Tenant.find_by!(key: "web").update!(state: "deleting")
    expect(described_class.refusal).to eq("Tenant web is being deleted: create one once it's gone.")
    expect(name_error("web")).to be_empty # one at a time comes first
    Tenant.find_by!(key: "web").update!(state: "ready")
    expect(described_class.refusal).to match(/\AChange #\d+ for the tenants file is still open\.\z/)
    ChangeRequest.update_all(state: "applied")
    expect(described_class.refusal).to be_nil
    expect(name_error("web")).to eq([ "web is a tenant already (ready). A new name can match a legacy tenant's, never another new tenant's." ])
    shape = [ "Use lower-case letters, digits and hyphens, starting with a letter, 24 at most: for example fleet-db." ]
    [ "Fleet DB", "a" * 25, "9lives", "fleet_db", "" ].each { expect(name_error(_1)).to eq(shape) }
    expect(name_error("network")).to eq([ "network is reserved: it's the root that holds the console's OPNsense rules. legacy, host and new are reserved too." ])
    expect(name_error("host")).to eq([ "host is reserved: it's the root that holds tenants' port groups. legacy, network and new are reserved too." ])
    expect(name_error("legacy")).to eq([ "legacy is reserved: legacy tenants' pages are under /tenants/legacy/. network, host and new are reserved too." ])
    expect(name_error("new")).to eq([ "new is reserved: it's Create tenant's own page, /tenants/new. legacy, network and host are reserved too." ])
    expect(name_error("legacy-fleet")).to eq([ "legacy-fleet is reserved: names starting legacy- are kept apart from legacy tenants (Ansible's group for legacy/<name> is tenant_legacy_<name>). " \
                                               "legacy, network, host and new are reserved too." ])
    expect(name_error("shop-private")).to eq([ "shop-private is reserved: names ending in -public, -protected or -private are kept for tenants' networks." ])
    expect(submit(name: "ci", postures: %w[secret]).last.errors[:postures]).to eq([ "Choose what will run here." ])
    expect(Tenant.networked.count).to eq(1)
  end

  it "refuses every name while the state bucket integration doesn't list tenants/, or isn't set up" do
    state_bucket!(prefixes: "projects/", actor: operator)
    expect(described_class.refusal).to eq("The state bucket integration doesn't list tenants/ among its prefixes, so a new tenant's state can't be written: " \
                                          "give its service account tenants/ too, then add the prefix in Settings, Integrations, and test it.")
    _, form = submit
    expect(form.errors[:base]).to eq([ described_class.refusal ])
    Integration.for("state_bucket").update_columns(settings: {})
    expect(described_class.refusal).to eq("The state bucket integration isn't set up: set it up in Settings, Integrations, first.")
    # A prefix saved before TENANT-CREATE is read as the list's one prefix.
    Integration.for("state_bucket").update_columns(settings: { "bucket" => "b-ucket", "prefix" => "tenants/" })
    expect(described_class.refusal).to be_nil
    expect(ChangeRequest.count).to eq(0)
  end

  it "says why when the posture is used up, under the postures, holding nothing" do
    allow(Tenants).to receive(:posture_for).and_call_original
    allow(Tenants).to receive(:posture_for).with("public").and_return(Tenants.posture_for("public").with(vlans: 2801..2801))
    new_tenant!("ci", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28")
    change, form = submit(postures: %w[public])
    expect(change).to be_nil
    expect(form.errors[:postures]).to eq([ "Public is full: every VLAN ID in 2801–2801 is taken. Delete a tenant first, or choose protected or private." ])
    expect(described_class.full("protected")).to be_nil
    allow(Tenants).to receive(:posture_for).with("private").and_return(Tenants.posture_for("private").with(pool: IPAddr.new("10.29.192.0/28")))
    new_tenant!("db", posture: "private", vlan_id: 2901, subnet: "10.29.192.0/28")
    expect(described_class.full("private")).to eq("Private is full: every /28 in 10.29.192.0/28 is taken. Delete a tenant first, or choose public or protected.")
    expect(Tenant.exists?(key: "web")).to be(false)
    expect(ChangeRequest.count).to eq(0)
  end

  it "says why when the posture ran out between the check and the lock" do
    allow(described_class).to receive(:full).and_return(nil)
    allow(Tenants).to receive(:posture_for).and_call_original
    allow(Tenants).to receive(:posture_for).with("public").and_return(Tenants.posture_for("public").with(vlans: 2801..2801))
    new_tenant!("ci", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28")
    change, form = submit(postures: %w[public])
    expect(change).to be_nil
    expect(form.errors[:base]).to eq([ "Every public VLAN ID (2801-2801) is taken." ])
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
    let(:root_files) { %w[backend.tf providers.tf variables.tf .terraform.lock.hcl].map { { "tenant_root" => { "tenant" => "fleet", "file" => _1, "bucket" => "tf-state-example" } } } }

    def change(files, root: "network") = ChangeRequest.new(root:, title: "x", kind: "tenant", files:).tap(&:validate)

    def tenants(step, entries = [ entry ]) = { "tenants" => { "tenant" => "fleet", "step" => step, "entries" => entries } }

    it "is the network project's, with the tenants file first naming its tenant and step" do
      expect(change([ tenants("create") ]).errors).to be_empty
      expect(change([ tenants("create") ])).to have_attributes(roots: %w[host network], writes_root?: false) # change 1 from before TENANT-CREATE
      expect(change([ tenants("create") ], root: "fleet").errors[:root]).to be_present
      expect(change([ tenants("move") ]).errors[:files]).to eq([ "must say which step of a tenant's creation or deletion this is" ])
      expect(change([ { "tenants" => { "tenant" => "shadetree", "step" => "assign", "entries" => [ entry ] } } ]).errors[:files]).to eq([ "must hold the tenant it's for" ])
      expect(change([ { "delete" => "tf-config/projects/fleet/instance_x.tf" } ]).errors[:files]).to eq([ "must be the tenants file first for a tenant change" ])
      expect(change([ { "tenants" => { "tenant" => "fleet", "step" => "create", "entries" => [ entry.merge("interface" => "lan") ] } } ]).errors[:files]).to eq([ "aren't generated files (ArgumentError)" ])
      expect(ChangeRequest.new(kind: "access", files: [ { "delete" => "x" } ]).then { [ _1.tenant_key, _1.tenant_step, _1.roots ] }).to eq([ nil, nil, [ nil ] ])
    end

    it "writes the tenant's four root files after the tenants file to create it, or alone to write its root (TENANT-CREATE)" do
      expect(change([ tenants("create"), *root_files ])).to have_attributes(errors: be_empty, roots: %w[fleet host network], writes_root?: true)
      expect(change(root_files)).to have_attributes(errors: be_empty, tenant_step: "root", tenant_key: "fleet", roots: [ "fleet" ])
      expect(change([ tenants("create"), *root_files.first(3) ]).errors[:files]).to eq([ "must be backend.tf, providers.tf, variables.tf, and .terraform.lock.hcl to create its tenant" ])
      expect(change([ tenants("create"), root_files[0], root_files[0], *root_files.drop(2) ]).errors[:files]).to include("can't name one file twice")
      expect(change([ tenants("create"), *root_files.map { _1.deep_merge("tenant_root" => { "tenant" => "web" }) } ]).errors[:files]).to eq([ "must name one tenant" ])
      expect(change([ tenants("create"), { "delete" => "tf-config/projects/fleet/instance_x.tf" }, *root_files.drop(1) ]).errors[:files]).to eq([ "must be the tenant's four root files to create its tenant" ])
      expect(change([ tenants("assign"), *root_files ]).errors[:files]).to eq([ "must be the tenants file alone for this step" ])
      expect(change([ *root_files, tenants("create") ]).errors[:files]).to eq([ "must be the tenant's four root files to write its root" ])
      expect(change(root_files.map { _1.deep_merge("tenant_root" => { "bucket" => "Not A Bucket" }) }).errors[:files]).to eq([ "aren't generated files (ArgumentError)" ])
    end

    it "drops a tenant's interface, then removes it, the network project before the host root, with its root's files (part 5)" do
      drop = change([ tenants("drop") ])
      expect(drop).to have_attributes(errors: be_empty, roots: [ "network" ])
      expect(change([ tenants("drop", [ entry.merge("interface" => "opt9") ]) ]).errors[:files]).to eq([ "must leave out the interface of the tenant it drops" ])
      remove = change([ tenants("remove", []) ])
      expect(remove).to have_attributes(errors: be_empty, roots: %w[network host])
      expect(change([ tenants("remove") ]).errors[:files]).to eq([ "must leave out the tenant it removes" ])
      deletes = Generated::TenantRoot.paths("fleet").map { { "delete" => _1 } }
      expect(change([ tenants("remove", []), *deletes ])).to have_attributes(errors: be_empty, roots: %w[network host])
      expect(change([ tenants("remove", []), *deletes.first(2) ]).errors[:files]).to eq([ "can delete only fleet's root files, all four, and its deploy key when removing it" ])
      expect(change([ tenants("remove", []), { "delete" => "tf-config/tenants/fleet/instance_web.tf" }, *deletes.drop(1) ]).errors[:files])
        .to eq([ "can delete only fleet's root files, all four, and its deploy key when removing it" ])
    end
  end
end
