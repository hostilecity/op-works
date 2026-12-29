require "rails_helper"

# Who uses an instance's PostgreSQL (POSTGRES-LISTEN): one change of its services file, with its port and what that opens or closes.
RSpec.describe PostgresUse do
  let(:operator) { create(:operator) }
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:had) { { "docker" => {}, "postgres" => { "app_user" => "pay", "app_databases" => [ "pay_production" ], "app_password" => { "secret" => "PAY_DB_PASSWORD" } } } }
  let(:payments) { railed_tenant!("payments", "protected", "private") }
  let(:db) { on_rail!(payments, "db-1", "private") }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "a" * 40)
    ServiceSecret.put!(name: "PAY_DB_PASSWORD", value: "only-for-this-spec", actor: operator)
  end

  def installed!(instance = db, services: had) = InstanceService.create!(tenant: instance.tenant, name: instance.name, state: "generated", services:, commit_sha: "a" * 40, synced_at: 1.day.ago)

  def choose(to, instance: db) = described_class.new(instance: instance.reload, to:)

  def errors(form) = form.tap(&:validate).errors.full_messages

  def open! = had["postgres"].merge("used_by" => "other_instances")

  it "opens the port to the rail in front, exposes it, and says so, in one change of its services file" do
    installed!
    form = choose("other_instances")
    expect([ form.now?, form.offered?, form.opens ]).to eq([ false, true, "Opens port 5432 to payments' protected instances, and to db-1's own rail." ])
    change = form.submit!(actor: operator)
    expect(form.errors).to be_empty
    expect(change).to have_attributes(kind: "services", title: "Let other instances use PostgreSQL on db-1 in payments", recorded_paths: [ "tf-config/tenants/payments/instance_db-1.services.yml", "tf-config/projects/network/access_tenant_payments.tf" ])
    expect(change.files.first.dig("services", "services", "postgres")).to eq(open!)
    opening = change.files.last.dig("tenant_access", "state", "openings").sole
    expect(opening).to include("from" => "payments/protected", "vm" => "db-1", "port" => "postgres")
    expect(change.reach).to eq("rules" => [ { "id" => opening["id"], "opening" => true, "tenant" => "payments", "from" => "payments/protected", "to" => "db-1", "vm" => "db-1", "port" => "postgres", "ports" => [ "5432" ], "protocol" => "TCP" } ],
                               "port" => { "operation" => "expose", "instance" => db.id, "vm" => "db-1", "name" => "postgres", "ports" => [ "5432" ], "protocol" => "TCP", "front" => "payments/protected" })
    expect(db.port_exposures).to be_empty # once it is applied
    expect(TenantAccessRequest.new(tenant: payments).refusal).to include("Change ##{change.id}")
    expect(ChangeTitle.new(change)).to have_attributes(now: "Let other instances use PostgreSQL on db-1", doing: "Letting other instances use PostgreSQL on db-1")
    expect(described_class.stale(change)).to be_nil
    expect(errors(choose("other_instances"))).to eq([ "Change ##{change.id} for db-1's services is still open." ])
  end

  it "opens nothing where no rail is in front, and still exposes the port" do
    one = on_rail!(railed_tenant!("shop", "protected"), "db-2", "protected")
    public_rail = on_rail!(railed_tenant!("web", "public", "protected"), "db-3", "public")
    { one => "Opens port 5432 to the other instances in shop.", public_rail => "Opens port 5432 to db-3's own rail." }.each do |instance, words|
      installed!(instance)
      form = choose("other_instances", instance:)
      expect(form.opens).to eq(words)
      expect(form.submit!(actor: operator)).to have_attributes(files: [ include("services") ], reach: { "rules" => [], "port" => include("operation" => "expose", "name" => "postgres").and(satisfy { !_1.key?("front") }) }, opens_reach?: false)
    end
    front = on_rail!(Tenant.find_by!(key: "web"), "db-4", "protected")
    expect(choose("other_instances", instance: front).opens).to eq("Opens port 5432 to web's public instances, and to db-4's own rail.")
  end

  it "uses a port that is exposed already as it is" do
    installed!
    db.port_exposures.create!(name: "db", ports: [ "5432" ], protocol: "TCP")
    rules_on_main!(payments, vms: { "db-1" => { "host" => "db-1.example.net", "rail" => "payments/private", "ports" => { "db" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } }, openings: [ { "id" => "o00000a", "from" => "payments/protected", "vm" => "db-1", "port" => "db" } ])
    change = choose("other_instances").submit!(actor: operator)
    expect([ change.files.size, change.reach["rules"], change.reach["port"]["name"] ]).to eq([ 1, [], "db" ])
  end

  it "closes it again: the opening, the file that had only that, then the port" do
    installed!(services: had.merge("postgres" => open!))
    port = db.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
    vms = { "db-1" => { "host" => "db-1.example.net", "rail" => "payments/private", "ports" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } }
    rules_on_main!(payments, vms:, openings: [ { "id" => "o00000a", "from" => "payments/protected", "vm" => "db-1", "port" => "postgres" } ])
    kept = ChangeRequest.new(root: "payments", kind: "services", files: [ { "services" => { "name" => "db-1", "services" => had } }, { "delete" => "tf-config/projects/network/access_tenant_payments.tf" } ])
    expect(kept.tap(&:validate).errors[:files]).to include("can delete only payments's instance files") # none but a change that closes its port
    expect(ExposeRequest.new(instance: db, operation: "remove", params: { name: "postgres" }).tap(&:validate).errors.full_messages).to eq([ "Apps on other instances use PostgreSQL through it. Change that on its PostgreSQL tab." ])
    form = choose("")
    expect(form.now?).to be(true)
    change = form.submit!(actor: operator)
    expect(change.files.first.dig("services", "services", "postgres")).to eq(had["postgres"])
    expect(change.files.last).to eq("delete" => "tf-config/projects/network/access_tenant_payments.tf")
    expect(change).to have_attributes(title: "Stop other instances using PostgreSQL on db-1 in payments", closes_reach?: true, opens_reach?: true, tenant_access_entries: { "payments" => nil })
    expect(change.reach["rules"].sole).to include("id" => "o00000a")
    expect(ChangeRequest.pending_tenant_access("payments")).to eq(change)
    written = change.dup.tap { _1.files = [ change.files.first, { "tenant_access" => { "tenant" => "payments", "state" => ChangeRequest.tenant_access_state("payments") } } ] }
    expect(written.tap(&:validate).errors[:reach]).to eq([ "must be the rules its files add" ]) # it says that it goes, and its file keeps it
    change.reload.update_columns(state: "applied", merge_sha: "e" * 40, merged_at: Time.current)
    expect(ChangeRequest.tenant_access_state("payments")).to be_nil
    expect(port.reload).to be_present # the worker's to take
  end

  it "leaves a port of more than PostgreSQL's open when it closes" do
    installed!(services: had.merge("postgres" => open!))
    db.port_exposures.create!(name: "all", ports: [ "5000:6000" ], protocol: "TCP")
    expect(choose("").submit!(actor: operator)).to have_attributes(reach: nil, files: [ include("services") ])
  end

  it "stays open while another tenant's rule uses its port, and says which" do
    installed!(services: had.merge("postgres" => open!))
    new_tenant!("lab")
    db.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
    vms = { "db-1" => { "host" => "db-1.example.net", "rail" => "payments/private", "ports" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } }
    rules_on_main!(payments, vms:, rules: [ { "id" => "r00000a", "from" => "tenant", "source" => "lab", "targets" => [ { "id" => "t00000a", "vm" => "db-1", "port" => "postgres" } ] } ])
    expect(errors(choose(""))).to eq([ "Tenant lab's rule uses its port. Remove it there first." ])
  end

  it "says when what it lists isn't so any more" do
    installed!
    change = choose("other_instances").submit!(actor: operator)
    change.reach["port"]["front"] = nil
    expect(described_class.stale(change)).to eq("the rails of payments changed since this was planned")
    change.reach["port"]["instance"] = 0
    expect(described_class.stale(change)).to eq("db-1 is gone")
    expect(described_class.stale(ChangeRequest.new)).to be_nil
    shut = ChangeRequest.new(reach: { "rules" => [], "port" => { "operation" => "remove", "instance" => db.id, "vm" => "db-1", "front" => "payments/protected" } })
    allow_any_instance_of(described_class).to receive(:rules).and_return([ {} ])
    expect(described_class.stale(shut)).to eq("another tenant's rule uses its port")
  end

  it "is never offered on the console's own instance or a legacy tenant's, nor opened where it can't be" do
    console = on_rail!(railed_tenant!("op-works", "protected"), "console", "protected")
    console_vm_in!("op-works")
    installed!(console)
    expect([ choose("other_instances", instance: console).offered?, errors(choose("other_instances", instance: console)) ]).to eq([ false, [ "Only apps on console can use its PostgreSQL." ] ])
    legacy = Instance.create!(tenant: "legacy/fleet", name: "old", address: "module.old", in_git: true, in_state: true, dns_name: "old.example.net")
    installed!(legacy)
    expect(errors(choose("other_instances", instance: legacy))).to eq([ "Only apps on old can use its PostgreSQL." ])
    expect(errors(choose("other_instances"))).to eq([ "PostgreSQL isn't on db-1." ])
    recorded = installed!(services: had.merge("postgres" => had["postgres"].merge("app_user" => "postgres")))
    expect(errors(choose("other_instances"))).to eq([ "Its application user is PostgreSQL's superuser, which can't connect from other instances." ])
    recorded.update!(services: had)
    db.port_exposures.create!(name: "postgres", ports: [ "5433" ], protocol: "TCP")
    expect(errors(choose("other_instances"))).to eq([ "db-1 exposes something else as postgres. Give that another name first." ])
    db.port_exposures.destroy_all
    db.update!(dns_name: nil)
    expect(errors(choose("other_instances"))).to eq([ "db-1 has no DNS record yet: choose this once it has one." ])
    db.update!(dns_name: "db-1.example.net")
    expect(errors(choose(""))).to eq([]) # its services change says that nothing changes
    expect(choose("").tap { |form| form.submit!(actor: operator) }.errors.full_messages).to eq([ "These are the services main has already: nothing to change." ])
  end

  it "says why its rules can't be written, found under the lock" do
    installed!
    form = choose("other_instances")
    allow_any_instance_of(TenantAccessRequest).to receive(:opening).and_raise(ArgumentError, "the file moved on")
    expect([ form.submit!(actor: operator), form.errors.full_messages, ChangeRequest.where(kind: "services").count ]).to eq([ nil, [ "The file moved on." ], 0 ])
  end
end
