require "rails_helper"

# Rename's form and its refusals (INSTANCE-RENAME), and what every other part of the console makes of an open or a merged one.
RSpec.describe RenameRequest do
  include ActiveJob::TestHelper

  let(:operator) { create(:operator) }
  let(:instance) { rename_instance! }

  before do
    new_tenant!("shop", root_written: true)
    vm_access!
  end

  def form(name = "shop-1", dns = nil, on: instance) = described_class.new(instance: on, name:, dns_label: dns)

  def said(form) = form.tap(&:valid?).errors.to_hash

  def short(on = instance) = described_class.new(instance: on.reload).blocked&.short

  describe "what it writes" do
    it "writes the instance under its new name with a moved block, and deletes the old file" do
      change = form.submit!(actor: operator)
      expect(change).to have_attributes(kind: "rename", root: "shop", renamed_from: "web-1", instance_name: "shop-1", title: "Rename web-1 to shop-1 in shop", roots: %w[shop], held_roots: %w[shop],
                                        dns_from: "web-1-vm.example.net", dns_to: "shop-1-vm.example.net", name_changes?: true, dns_changes?: true)
      expect(change.paths).to eq(%w[tf-config/tenants/shop/instance_shop-1.tf tf-config/tenants/shop/instance_web-1.tf])
      expect(change.files.first["write"]).to eq(rename_values("shop-1"))
      content = change.file_operations.first.last.content
      expect(content).to end_with("output \"shop-1-ipv4\" {\n  value = module.shop-1.ipv4\n}\n\nresource \"vsphere_virtual_disk\" \"web-1_data\" {\n#{content[/  size .*\z/m]}")
      expect(content).to end_with("\nmoved {\n  from = module.web-1\n  to   = module.shop-1\n}\n").and include('vmdk_path          = "volumes/web-1/data.vmdk"')
      expect(content).not_to include("dns_name", "create_before_destroy")
      expect(Generated::Header.state(content)).to eq(:intact)
      expect(AuditEvent.last.changeset).to include("name" => %w[web-1 shop-1], "dns_name" => %w[web-1-vm.example.net shop-1-vm.example.net])
    end

    it "says the DNS name in the file when it isn't <name>-vm, and in what first boot is given" do
      content = form("shop-1", "store").submit!(actor: operator).file_operations.first.last.content
      expect(content).to include(%(  dns_name         = "store"\n), %(  hostname   = "shop-1"\n  dns_name   = "store"\n  domain     = "example.net"\n))
    end

    # HOSTNAME-FIELD: named today as every instance is since, or by a name of its own.
    it "follows the name as the DNS name does today: with no -vm where it has none" do
      { "web-1" => "shop-1.example.net", "store" => "shop-1.example.net", "old-vm" => "shop-1-vm.example.net" }.each do |label, new|
        instance.update!(file_values: rename_values("web-1", dns_name: label), dns_name: "#{label}.example.net")
        expect(form.new_dns).to eq(new)
        expect(form("web-1", nil).then { [ _1.old_dns, _1.suggested_label ] }).to eq([ "#{label}.example.net", label ])
      end
      instance.update!(file_values: rename_values("web-1", dns_name: "web-1"), dns_name: "web-1.example.net")
      expect(form.submit!(actor: operator).files.first["write"]).to eq(rename_values("shop-1", dns_name: "shop-1"))
    end

    it "suggests no -vm to a new instance whose own name ends in it" do
      instance.update!(name: "web-vm", address: "module.web-vm", file_values: rename_values("web-vm", dns_name: "web-vm"), dns_name: "web-vm.example.net")
      expect(form("shop-1", nil)).to have_attributes(old_dns: "web-vm.example.net", suffix: "", suggested_label: "shop-1", new_dns: "shop-1.example.net")
    end

    it "refuses a DNS name that is one of the domains itself" do
      cloudflare_checked!("example.net", "staging.example.net")
      expect(form("staging", "staging").tap(&:valid?).errors[:dns_label]).to eq([ "staging.example.net is a domain of its own. Choose another" ])
    end

    it "drops a DNS name that is <name>-vm again" do
      instance.update!(file_values: rename_values("web-1", dns_name: "shop-1-vm"), dns_name: "shop-1-vm.example.net")
      change = form.submit!(actor: operator)
      expect(change.files.first["write"]).not_to have_key("dns_name")
      expect(change).not_to be_dns_changes
    end

    it "changes the DNS name alone, with nothing moved or deleted" do
      rules!
      services!("shop", "web-1", tunnel_services(route("app.example.net", "web-1")))
      services_change!("shop", "web-1")
      change = form("web-1", "store").submit!(actor: operator)
      expect(change).to have_attributes(title: "Change web-1's DNS name to store.example.net in shop", name_changes?: false, dns_changes?: true, renamed_from: "web-1", roots: %w[shop network],
                                        rename_tunnels: [ %w[shop web-1] ], rename_hostnames: %w[app.example.net])
      expect(change.paths).to eq(%w[tf-config/tenants/shop/instance_web-1.tf tf-config/projects/network/access_tenant_shop.tf])
      expect(change.tenant_access_for("shop")["vms"]["web-1"]["host"]).to eq("store.example.net")
      expect(change.tenant_access_for("shop")["moved"]).to eq([])
      expect(change.file_operations.first.last.content).not_to include("moved {")
    end

    # A merged change that installed the tunnel, as main has its file from.
    def services_change!(tenant, name, routes: [])
      values = { "name" => name, "tunnel_name" => "edge", "account_id" => "a" * 32, "dns_zone" => "example.net", "routes" => routes, "install" => true }
      change = ChangeRequest.new(root: tenant, kind: "services", title: "Install Cloudflare Tunnel on #{name}", files: [ { "services" => { "name" => name, "services" => {} } }, { "tunnel" => values } ], state: "applied", merge_sha: "d" * 40,
                                 merged_at: 2.days.ago, target_path: Generated::ServicesFile.path_for(tenant, name), **ChangeRequest.requested_by(Audit::SYSTEM))
      change.save!(validate: false)
      change
    end

    it "takes its services, tunnel and Cloudflare Access with it, and every tunnel and rule that names it, in every tenant" do
      new_tenant!("edge", root_written: true)
      new_tenant!("app", root_written: true)
      services!("shop", "web-1", tunnel_services(route("self.example.net", "web-1")))
      services_change!("shop", "web-1", routes: %w[self.example.net])
      services!("edge", "tunnel-1", tunnel_services(route("app.example.net", "web-1"), route("other.example.net", "db-1")))
      services!("edge", "tunnel-2", tunnel_services(route("other2.example.net", "db-1")))
      hosts = [ { "hostname" => "app.example.net", "allow" => "team", "session" => "24h", "bypass" => [] } ]
      ChangeRequest.create!(root: "shop", kind: "access_control", title: "Protect", files: [ { "access_control" => { "tenant" => "shop", "name" => "web-1", "hostnames" => hosts } } ], state: "applied", merge_sha: "e" * 40, merged_at: 1.day.ago,
                            **ChangeRequest.requested_by(Audit::SYSTEM))
      rules!
      rules!("app", vms: { "db-1" => { "host" => "db-1-vm.example.net", "ports" => { "pg" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } },
                    rules: [ { "id" => "r000002", "from" => "instance", "source" => "web-1", "source_host" => "web-1-vm.example.net", "source_network" => "public", "reason" => "web-1 reads it", "targets" => [ { "id" => "t000002", "vm" => "db-1", "port" => "pg" } ] } ])

      change = form.submit!(actor: operator)
      root = "tf-config/tenants"
      expect(change.paths).to eq([ "#{root}/shop/instance_shop-1.tf", "#{root}/shop/instance_web-1.tf", "#{root}/shop/instance_shop-1.services.yml", "#{root}/shop/instance_web-1.services.yml", "#{root}/shop/instance_shop-1.tunnel.tf",
                                   "#{root}/shop/instance_web-1.tunnel.tf", "#{root}/shop/access_control_shop-1.tf", "#{root}/shop/access_control_web-1.tf", "#{root}/edge/instance_tunnel-1.services.yml",
                                   "tf-config/projects/network/access_tenant_app.tf", "tf-config/projects/network/access_tenant_shop.tf" ])
      expect(change).to have_attributes(roots: %w[shop network], held_roots: %w[shop network edge], rename_hostnames: %w[app.example.net self.example.net], rename_tunnels: [ %w[edge tunnel-1], %w[shop web-1] ])

      contents = change.file_operations.select { _1.first == :write }.to_h { |_, file| [ File.basename(file.path), file.content ] }
      expect(contents["instance_shop-1.tunnel.tf"]).to include('name       = "edge"', 'routes     = ["self.example.net"]').and end_with("\nmoved {\n  from = module.tunnel_web-1\n  to   = module.tunnel_shop-1\n}\n")
      expect(contents["access_control_shop-1.tf"]).to include("app.example.net").and end_with("\nmoved {\n  from = module.access_control_web-1\n  to   = module.access_control_shop-1\n}\n")
      shop = contents["access_tenant_shop.tf"]
      expect(shop).to include('host = "shop-1-vm.example.net"', 'vm = "shop-1"', %(from = module.access_tenant_shop.opnsense_firewall_alias.hosts["web-1"]\n  to   = module.access_tenant_shop.opnsense_firewall_alias.hosts["shop-1"]),
                              %(from = module.access_tenant_shop.opnsense_firewall_alias.ports["web-1/https"]))
      app = change.tenant_access_for("app")["rules"].sole
      expect(app).to include("source" => "shop-1", "source_host" => "shop-1-vm.example.net", "reason" => "web-1 reads it") # the owner's words stay
      expect(change.tenant_access_for("app")["moved"]).to eq([])
    end

    it "is refused with files that aren't a rename's" do
      change = rename_change!(instance, state: "rejected")
      broken = ->(files, **over) { ChangeRequest.new(root: "shop", kind: "rename", title: "x", files:, renamed_from: "web-1", rename_facts: change.rename_facts, **ChangeRequest.requested_by(Audit::SYSTEM), **over).tap(&:valid?).errors[:files] }
      expect(broken.(change.files)).to eq([])
      expect(broken.(change.files.first(1)).sole).to include("delete its instance file")
      expect(broken.([ change.files.first.except("moved_from"), change.files.last ]).sole).to include("must move everything")
      expect(broken.(change.files + [ { "access" => { "name" => "web-1", "state" => nil } } ])).not_to be_empty
      expect(broken.(change.files + [ { "delete" => "tf-config/tenants/shop/instance_db-1.tf" } ]).sole).to include("only web-1's own files")
      same = [ { "write" => rename_values("web-1") }, { "delete" => "tf-config/tenants/shop/instance_web-1.services.yml" } ]
      expect(broken.(same).sole).to include("only the DNS name changes")
      expect(ChangeRequest.new(kind: "resize", renamed_from: "web-1").tap(&:valid?).errors).to be_added(:renamed_from, :present)
    end
  end

  describe "why it can't be renamed" do
    it "is offered for a protected instance too" do
      instance.update!(protected: true)
      expect(short).to be_nil
      expect(form.submit!(actor: operator)).to be_persisted
    end

    it "is refused on what the instance is" do
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      expect(short).to eq("Runs this console: can't be renamed")
      allow(MoveRequest).to receive(:console_vm?).and_return(false)
      { { power_state: "off" } => "Powered off: start it first", { in_state: false } => "Not created yet", { in_git: false } => "Already being removed" }.each do |attributes, words|
        instance.update!(**attributes)
        expect(short).to eq(words)
        instance.update!(power_state: "on", in_state: true, in_git: true)
      end
      instance.update!(file_values: rename_values.except("disk_label"))
      expect(short).to eq("Refresh first: its disk isn't read yet")
      instance.update!(file_values: nil)
      expect(short).to eq("Managed by hand: can't be renamed here")
    end

    it "is refused without Instance access, with the runner, or with a services or tunnel file by hand" do
      services = services!("shop", "web-1", { "github_runner" => { "target" => "org:acme" } })
      expect(short).to eq("Remove [GitHub runner] first")
      services.update!(services: tunnel_services)
      expect(short).to eq("Its [Cloudflare Tunnel] is managed by hand")
      services.update!(services: {}, state: "edited")
      expect(short).to eq("Its [services] are managed by hand")
      allow(Integration).to receive(:for).with("vm_access").and_return(instance_double(Integration, set_up?: false))
      expect(short).to eq("Set up [Instance access] first")
    end

    it "waits for a failed change that keeps rules in a file the rename writes, even one that takes the instance out, but for no other" do
      new_tenant!("fleet")
      failed = lambda do |tenant, rules|
        rules!(tenant, vms: {}, rules:).tap { _1.update!(state: "failed", merge_sha: nil, merged_at: nil, joined_from: { "operations" => [ "x" ] }) }
      end
      rules!
      elsewhere = failed.("fleet", [])
      expect(elsewhere.replan?).to be(true)
      expect(form.refusal).to be_nil
      out = failed.("shop", [])
      expect(form.refusal).to eq("Change ##{out.id} is open: finish it first.")
      out.update!(state: "rejected")
      expect(form.refusal).to be_nil
      from_it = elsewhere.files.first.deep_dup.tap { _1["tenant_access"]["state"]["rules"] = [ { "id" => "r000002", "from" => "instance", "source" => "web-1", "targets" => [] } ] }
      elsewhere.update_columns(files: [ from_it ]) # names it, in a file main doesn't have
      expect(form.refusal).to eq("Change ##{elsewhere.id} is open: finish it first.")
    end

    it "is refused while a change is open on it, its tenant's root, the rules that name it or a tunnel that routes to it" do
      open = lambda do |**attributes|
        change = ChangeRequest.new(title: "x", state: "waiting_for_approval", **ChangeRequest.requested_by(Audit::SYSTEM), **attributes)
        change.save!(validate: false)
        words = short
        change.update_columns(state: "rejected")
        words
      end
      expect(open.(root: "shop", kind: "resize", files: [], target_path: "tf-config/tenants/shop/instance_web-1.tf")).to eq("[Finish the open change] first")
      expect(open.(root: "shop", kind: "resize", files: [], target_path: "tf-config/tenants/shop/instance_db-1.tf")).to eq("[Finish the open change] first")
      network = { root: "network", kind: "access", target_path: "tf-config/projects/network/access_tenant_app.tf", files: [ { "tenant_access" => { "tenant" => "app", "state" => { "vms" => {}, "rules" => [] } } } ] }
      expect(open.(**network)).to be_nil
      new_tenant!("edge", root_written: true)
      services!("edge", "tunnel-1", tunnel_services(route("app.example.net", "web-1")))
      expect(open.(root: "edge", kind: "services", files: [], target_path: "tf-config/tenants/edge/instance_tunnel-1.services.yml")).to eq("[Finish the open change] first")
      rules!
      expect(open.(**network)).to eq("[Finish the open change] first")
    end

    it "waits for a move or another rename that holds a root, a rebuild, and its own move's tidying" do
      other = rename_change!(rename_instance!("db-1"), name: "db-2", state: "failed", merge_sha: "f" * 40, merged_at: Time.current)
      RootHold.take!(other, other.held_roots)
      expect(short).to eq("[Finish the rename under way] first")
      expect(ChangeRequest.hold_refusal(%w[shop])).to eq("Tenant shop is held by rename ##{other.id} (db-2): resume or finish it first.")
      expect { ChangeRequest.propose!(root: "shop", kind: "resize", title: "x", files: [ { "write" => rename_values("web-1") } ], actor: operator) }.to raise_error(ChangeRequest::Held)
      RootHold.release!(other)
      other.update_columns(state: "applied")
      allow(RebuildRequest).to receive(:rebuild_refusal).and_return("web-1 is being rebuilt")
      expect(short).to eq("After the rebuild")
    end

    it "is refused while its access rules, or rules from it, are in files of the older kind" do
      state = { "network" => "public", "host" => "web-1-vm.example.net", "exposures" => {}, "grants" => [], "egress" => [ { "id" => "e000001", "alias" => "web", "ports" => "443", "protocol" => "TCP" } ] }
      own = ChangeRequest.create!(root: "network", kind: "access", title: "Access", files: [ { "access" => { "name" => "web-1", "state" => state } } ], state: "applied", merge_sha: "a" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(Audit::SYSTEM))
      expect(short).to eq("Its [access rules] must join its tenant's first")
      own.update_columns(files: [ { "access" => { "name" => "db-1", "state" => state.merge("grants" => [ { "from" => "instance", "source" => "web-1" } ]) } } ], target_path: "tf-config/projects/network/access_db-1.tf")
      expect(short).to eq("Its [access rules] must join its tenant's first")
    end
  end

  describe "the names" do
    it "refuses what isn't a name, and one that is taken in any tenant" do
      expect(said(form("Shop_1"))[:name].sole).to start_with("Use 2 to 63 lowercase letters")
      expect(said(form("placement"))).to eq(name: [ "placement is reserved" ])
      new_tenant!("app", root_written: true)
      rename_instance!("db-1", tenant: "app")
      expect(said(form("db-1"))[:name]).to eq([ "db-1 is already an instance in app" ])
      gone = rename_instance!("old-1", removed_at: 1.day.ago)
      expect(said(form("old-1"))).to eq(name: [ "shop had an instance named old-1" ])
      gone.update!(tenant: "app")
      expect(form("old-1")).to be_valid
      Volume.create!(tenant: "app", address: "vsphere_virtual_disk.old-1_data", path: "volumes/old-1/data.vmdk", name: "data", volumes_file: "old-1", observed_at: Time.current)
      expect(said(form("old-1"))).to eq(name: [ "old-1's volumes are still kept in app" ])
      services!("app", "db-1", { "backup_agent" => { "method" => "pg_dump", "folder" => "first-1" } })
      expect(said(form("first-1"))).to eq(name: [ "db-1's backups are kept under first-1" ])
      open = rename_change!(Instance.find_by!(name: "db-1"), name: "db-2")
      expect(said(form("db-2"))).to eq(name: [ "db-2 is already used by change ##{open.id} in app" ])
    end

    it "takes back its own first name, whose folder its backups are in" do
      services!("shop", "web-1", { "backup_agent" => { "method" => "pg_dump", "folder" => "first-1" } })
      expect(form("first-1")).to be_valid
    end

    it "needs a DNS name of its own past 60 characters, one label, and not another's" do
      long = "a" * 61
      expect(said(form(long))).to eq(dns_label: [ "Use at most 63 characters" ])
      expect(form(long, "store")).to be_valid
      expect(said(form("shop-1", "a.b"))[:dns_label].sole).to start_with("Use lowercase letters")
      rename_instance!("db-1")
      expect(said(form("shop-1", "db-1-vm"))).to eq(dns_label: [ "db-1-vm.example.net already exists" ])
      services!("shop", "db-1", tunnel_services(route("www.example.net", "db-1")))
      expect(said(form("shop-1", "www"))).to eq(dns_label: [ "www.example.net already exists" ])
    end

    it "isn't a name every machine reads as something else, a requested instance's, or a public hostname of a service or an open change" do
      expect(said(form("shop-1", "wpad"))).to eq(dns_label: [ "wpad is reserved" ])
      expect(said(form("localhost", "shop-1"))).to eq(name: [ "localhost is reserved" ])
      services!("shop", "stats-1", { "plausible" => { "hostname" => "stats.example.net" } })
      expect(said(form("shop-1", "stats"))).to eq(dns_label: [ "stats.example.net is plausible's public hostname on stats-1. Choose another" ])
      new_tenant!("app", vlan_id: 2790, subnet: "10.27.193.0/28", root_written: true)
      asked = ChangeRequest.create!(root: "app", kind: "request", title: "Request app-1", files: [ { "write" => rename_values("app-1", dns_name: "app-1") } ], **ChangeRequest.requested_by(operator))
      expect(said(form("shop-1", "app-1"))).to eq(dns_label: [ "app-1.example.net is app-1's DNS name, in change ##{asked.id}. Choose another" ])
    end

    it "keeps the DNS name an address in Settings uses, and lets the name change" do
      Integration.new(provider: "fleet_cmdb", settings: { "url" => "https://web-1-vm.example.net:8443/", "dashboard_url" => "https://fleet.example.net" }).save!(validate: false)
      expect(said(form)).to eq(dns_label: [ "Fleet agents report to web-1-vm.example.net, so keep it as the DNS name" ])
      expect(form("shop-1", "web-1-vm")).to be_valid
      Integration.where(provider: "fleet_cmdb").update_all(provider: "vsphere", settings: { "server" => "web-1-vm.example.net" })
      expect(said(form)).to eq(dns_label: [ "ESXi host in Settings uses web-1-vm.example.net, so keep it as the DNS name" ])
    end

    it "shows what it has until something is typed, and does nothing without a change" do
      shown = described_class.new(instance:)
      expect(shown).to have_attributes(name: "web-1", dns_label: "web-1-vm", old_dns: "web-1-vm.example.net")
      expect(said(shown)).to eq(base: [ "That is its name already." ])
      expect(form.conflict_message).to include("web-1 or shop-1")
      expect(form("web-1", "web-1-vm").submit!(actor: operator)).to be_nil
    end
  end

  describe "while it is open" do
    let!(:change) { form.submit!(actor: operator).tap { _1.update!(state: "waiting_for_approval", plan_hash: "h") } }

    it "holds both names, and every other change of the instance waits" do
      expect(VmRequest.name_holder("web-1")).to eq(instance)
      expect(VmRequest.name_holder("shop-1")).to eq(change)
      expect(ChangeRequest.pending_for(instance)).to eq(change)
      expect(ResizeRequest.new(instance:).blocked.message).to include("change waiting (##{change.id})")
      expect(ServicesRequest.new(instance:).pending_change).to eq(change)
      expect(AccessControlRequest.new(instance:, operation: "install").refusal).to eq("Change ##{change.id} renames web-1: finish it first.")
      expect(form("shop-2").tap(&:valid?).errors[:base].sole).to include("##{change.id}")
      retire = ChangeRequest.new(kind: "retire", root: "shop", target_path: "tf-config/tenants/shop/instance_web-1.tf")
      expect(retire).to be_name_in_use
    end

    it "can be approved while nothing that names the instance changed, and not after" do
      expect(change.rename_refusal).to be_nil
      rules!
      expect(change.rename_refusal).to eq("What names web-1 changed since this was opened: reject it, then rename again.")
      expect(change.approve!(actor: operator, plan_hash: "h")).to be(false)
      ChangeRequest.where(kind: "access").update_all(state: "rejected", merged_at: nil, merge_sha: nil)
      instance.update!(power_state: "off")
      expect(change.rename_refusal).to include("powered off")
      instance.update!(power_state: "on")
      expect(change.approve!(actor: operator, plan_hash: "h")).to be(true)
      instance.update!(removed_at: Time.current)
      expect(change.rename_refusal).to eq("web-1 is no longer in shop.")
      change.update!(merge_sha: "b" * 40)
      expect(change.rename_refusal).to be_nil
      expect(ChangeRequest.new(kind: "resize").rename_refusal).to be_nil
    end
  end

  it "holds the old name until it is done, once the records have the new one" do
    change = form.submit!(actor: operator)
    change.update!(state: "failed", merge_sha: "b" * 40, rename_step: "renamed")
    instance.update!(name: "shop-1")
    expect(VmRequest.name_holder("web-1")).to eq(change)
    change.update!(state: "applied")
    expect(VmRequest.name_holder("web-1")).to be_nil
  end

  describe "what main has, once it is merged" do
    it "reads the rules, the tunnel, Cloudflare Access and the changes before it under the new name" do
      rules!
      hosts = [ { "hostname" => "app.example.net", "allow" => "team", "session" => "24h", "bypass" => [] } ]
      ChangeRequest.create!(root: "shop", kind: "access_control", title: "Protect", files: [ { "access_control" => { "tenant" => "shop", "name" => "web-1", "hostnames" => hosts } } ], state: "applied", merge_sha: "e" * 40, merged_at: 1.day.ago,
                            **ChangeRequest.requested_by(Audit::SYSTEM))
      before = ChangeRequest.new(root: "shop", kind: "services", title: "Services", files: [], state: "applied", target_path: "tf-config/tenants/shop/instance_web-1.services.yml", **ChangeRequest.requested_by(Audit::SYSTEM))
      before.save!(validate: false)
      change = rename_change!(instance)
      expect(ChangeRequest.pending_tenant_access("shop")).to eq(change)
      expect(ChangeRequest.open_on(%w[network])).to eq([ change ])
      expect(TenantAccessRequest.new(tenant: Tenant.by_key("shop")).refusal).to include("renames web-1, which shop's rules name")
      expect(ChangeRequest.renaming("shop")).to eq([])
      expect(AccessControl.new(instance).pending_change).to be_nil

      change.update!(state: "applying", approved_plan_hash: "h", merge_sha: "b" * 40, merged_at: Time.current)
      expect(ChangeRequest.renaming("shop")).to eq([ %w[web-1 shop-1] ])
      expect(ChangeRequest.moving_names("shop")).to eq(%w[web-1 shop-1])
      expect(ChangeRequest.tenant_access_state("shop")["vms"].keys).to eq(%w[shop-1])
      expect(ChangeRequest.tenant_access_states_on_main.keys).to eq(%w[shop])

      change.update!(state: "applied", rename_step: "done")
      instance.update!(name: "shop-1", address: "module.shop-1")
      expect(AccessControl.new(instance).main).to eq(hosts)
      expect(AccessControl.on_main.keys).to eq(%w[tf-config/tenants/shop/access_control_shop-1.tf])
      found = ChangeRequest.through_renames(instance) { Generated::ServicesFile.path_for("shop", _1) }
      expect(found).to eq([ before ])
      later = before.dup.tap { _1.save!(validate: false) } # another web-1's, since
      expect(ChangeRequest.through_renames(instance) { Generated::ServicesFile.path_for("shop", _1) }).not_to include(later)
      expect(ServiceMarketplace.new(instance).retry_install?).to be(false)
    end

    it "reads its tunnel from the rename" do
      values = { "name" => "shop-1", "tunnel_name" => "edge", "account_id" => "a" * 32, "dns_zone" => "example.net", "routes" => [] }
      change = rename_change!(instance)
      change.update!(files: change.files + [ { "tunnel" => values, "moved_from" => "web-1" } ], state: "applied", merge_sha: "b" * 40, merged_at: Time.current)
      instance.update!(name: "shop-1", address: "module.shop-1")
      expect(ServicesRequest.new(instance:).tunnel_on_main).to eq(values.except("routes"))
    end

    it "keeps a services change of a tunnel waiting for the rename that writes its file" do
      new_tenant!("edge", root_written: true)
      services!("edge", "tunnel-1", tunnel_services(route("app.example.net", "web-1")))
      change = form.submit!(actor: operator)
      tunnel = rename_instance!("tunnel-1", tenant: "edge")
      expect(ServicesRequest.new(instance: tunnel).pending_change).to eq(change)
    end
  end

  it "refuses a new instance the name another one's backups are kept under" do
    services!("shop", "shop-1", { "backup_agent" => { "method" => "pg_dump", "folder" => "web-9" } })
    request = VmRequest.new(family: "debian13", tenant: "shop", name: "web-9")
    request.valid?
    expect(request.errors[:name]).to include("web-9 is where shop-1's backups are kept in the bucket: choose another name")
  end
end
