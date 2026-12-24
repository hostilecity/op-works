require "rails_helper"

# Tenants (ACCESS-SEGMENTS, ADR 0021, ADR 0023): the posture ranges in config/console.yml, each new tenant's VLAN and
# /28, and the two kinds of tenant row (TENANT-RENAME).
RSpec.describe Tenant do
  def allocate(name, posture) = described_class.allocate!(name:, posture:)

  # A row the database itself refuses, in a savepoint so the example's transaction goes on.
  def insert(row) = described_class.transaction(requires_new: true) { described_class.insert!(row) }

  # A posture's settings, changed for one example.
  def posture_with(name, **changes)
    changed = Tenants.posture_for(name).with(**changes)
    allow(Tenants).to receive(:posture_for).and_call_original
    allow(Tenants).to receive(:posture_for).with(name).and_return(changed)
  end

  it "takes the posture's next free VLAN ID and /28, with the gateway first and 13 addresses for VMs" do
    a = allocate("fleet", "protected")
    expect(a).to have_attributes(key: "fleet", legacy: false, root: "tf-config/tenants/fleet", state_prefix: "tenants/fleet", root_written: false,
                                 vlan_id: 2701, cidr: "10.27.192.0/28", state: "creating", interface_name: "t_fleet")
    expect(a.gateway.to_s).to eq("10.27.192.1")
    expect(a.pool_range.map(&:to_s)).to eq(%w[10.27.192.2 10.27.192.14])
    expect(a.network.include?(IPAddr.new("10.27.192.9"))).to be(true)
    b = allocate("shadetree", "protected")
    expect([ b.vlan_id, b.cidr ]).to eq([ 2702, "10.27.192.16/28" ])
    expect(allocate("homealert", "private")).to have_attributes(vlan_id: 2901, cidr: "10.29.192.0/28")
    a.destroy
    expect(allocate("fleet", "public")).to have_attributes(vlan_id: 2801, cidr: "10.28.192.0/28")
    expect(described_class.room).to eq("public" => 98, "protected" => 98, "private" => 98)
  end

  it "reuses what a removed tenant freed, and refuses a second tenant of a name, a bad name or a reserved one" do
    allocate("fleet", "protected")
    gone = allocate("shadetree", "protected")
    allocate("homealert", "protected")
    gone.destroy
    expect(allocate("shadetree", "protected")).to have_attributes(vlan_id: 2702, cidr: "10.27.192.16/28")
    expect { allocate("fleet", "private") }.to raise_error(ArgumentError, "tenant fleet already exists")
    expect { allocate("Nope", "private") }.to raise_error(ArgumentError)
    expect { allocate("host", "private") }.to raise_error(ActiveRecord::RecordInvalid, /Name is reserved/)
    expect { allocate("legacy-fleet", "private") }.to raise_error(ActiveRecord::RecordInvalid, /Name is reserved/)
    expect { allocate("web", "secret") }.to raise_error(ArgumentError, /secret isn't a posture/)
  end

  it "refuses when the posture's VLAN IDs or /28s are used up" do
    posture_with("public", vlans: 2801..2801)
    allocate("fleet", "public")
    expect { allocate("shadetree", "public") }.to raise_error(ArgumentError, "every public VLAN ID (2801-2801) is taken")
    posture_with("public", vlans: 2801..2802, pool: IPAddr.new("10.28.192.0/28")) # a one-/28 pool, which config refuses
    expect { allocate("shadetree", "public") }.to raise_error(ArgumentError, "10.28.192.0/28 has no free /28")
  end

  it "won't hold a new tenant without a VLAN, a /28 or a state, as the database refuses too" do
    expect { described_class.new_tenant(name: "web", posture: "public", subnet: "10.28.192.0/28", state: "ready").save! }.to raise_error(ActiveRecord::RecordInvalid, /Vlan can't be blank/)
    expect { described_class.new_tenant(name: "web", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28").save! }.to raise_error(ActiveRecord::RecordInvalid, /State must be one of/)
    row = { key: "web", name: "web", root: "tf-config/tenants/web", state_prefix: "tenants/web", posture: "public", state: "ready" }
    expect { insert(row.merge(vlan_id: 2801, subnet: "10.28.192.0/24")) }.to raise_error(ActiveRecord::StatementInvalid, /tenants_vlan_and_28/)
    expect { insert(row.merge(subnet: "10.28.192.0/28")) }.to raise_error(ActiveRecord::StatementInvalid, /tenants_network_only_new/)
  end

  it "keeps a legacy tenant without a network, its key, root and state prefix from its name (TENANT-RENAME)" do
    fleet = described_class.find_by!(key: "legacy/fleet")
    expect(fleet).to have_attributes(name: "fleet", legacy: true, root: "tf-config/projects/fleet", state_prefix: "projects/fleet", root_written: true, label: "fleet (Legacy)",
                                     audit_label: "Tenant fleet (Legacy)", network_tenant: nil)
    fleet.assign_attributes(posture: "public", vlan_id: 2801)
    expect(fleet).not_to be_valid
    expect(fleet.errors[:posture]).to eq([ "isn't a legacy tenant's: legacy tenants are never converted" ])
    other = described_class.new(key: "fleet", name: "fleet", legacy: true, root: "tf-config/tenants/fleet", state_prefix: "tenants/fleet")
    expect(other).not_to be_valid
    expect(other.errors.to_hash.keys).to contain_exactly(:key, :root, :state_prefix)
    expect { insert({ key: "fleet", name: "fleet", legacy: true, root: "tf-config/projects/fleet", state_prefix: "projects/fleet" }) }
      .to raise_error(ActiveRecord::StatementInvalid, /tenants_key_from_name/)
    expect { insert({ key: "legacy/x", name: "x", legacy: true, root: "tf-config/tenants/x", state_prefix: "projects/x" }) }
      .to raise_error(ActiveRecord::StatementInvalid, /tenants_root_from_name/)
    expect { insert({ key: "legacy/X", name: "X", legacy: true, root: "tf-config/projects/X", state_prefix: "projects/X" }) }
      .to raise_error(ActiveRecord::StatementInvalid, /tenants_name_shape/)
    expect(described_class.by_key("../x")).to be_nil
    page = TenantPage.new(fleet)
    expect([ page.state, page.current_change, page.vm_count, page.full?, page.refusal, page.only_full?, page.made?, page.retry_assignment? ]).to eq([ [ :off, "Legacy" ], nil, nil, false, nil, false, true, false ])
    expect { TenantPage.new("legacy/fleet") }.to raise_error(ArgumentError, "a page needs a tenant")
  end

  it "lets a new tenant share a legacy tenant's name, as its network tenant, and counts the legacy one's VMs on its /28" do
    fleet = new_tenant!("fleet")
    legacy = described_class.find_by!(key: "legacy/fleet")
    expect(legacy.network_tenant).to eq(fleet)
    expect(fleet.network_tenant).to eq(fleet)
    expect(fleet.placement_keys).to eq(%w[fleet legacy/fleet])
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, network: "tenant")
    Instance.create!(tenant: "legacy/fleet", name: "old", address: "module.old", in_git: true, network: "public")
    expect(fleet.vm_count).to eq(1)
  end

  it "lists new tenants first, then legacy ones, each by name" do
    allocate("shadetree", "public")
    allocate("fleet", "protected")
    expect(described_class.ordered.pluck(:key)).to eq(%w[fleet shadetree legacy/fleet legacy/homealert legacy/platform legacy/shadetree])
  end
end

RSpec.describe Tenants do
  let(:config) { Rails.configuration.x.console }
  let(:good) do
    { postures: { public: { pool: "10.28.192.0/20", vlans: "2801-2899", parent: "igb2", vswitch: "vSwitch1" },
                  protected: { pool: "10.27.192.0/20", vlans: "2701-2799", parent: "igb1", vswitch: "vSwitch0" },
                  private: { pool: "10.29.192.0/20", vlans: "2901-2999", parent: "igb3", vswitch: "vSwitch2" } },
      reserved: { subnets: %w[10.27.0.0/24 10.28.0.0/24 10.27.70.0/24], vlans: [ 70, 140 ] } }
  end

  def with(tenants)
    allow(config).to receive(:fetch).and_call_original
    allow(config).to receive(:fetch).with(:tenants).and_return(tenants)
  end

  it "accepts the shipped settings: three postures of 256 /28s each, clear of the legacy /24s and the other reserved ones" do
    expect(described_class.check!).to be(true)
    expect(described_class.postures.transform_values { _1.subnets.size }).to eq("public" => 256, "protected" => 256, "private" => 256)
    expect(described_class.reserved[:subnets].map(&:to_s)).to include("10.27.0.0", "10.28.0.0", "10.29.0.0")
    expect(described_class.reserved[:vlans]).to eq([ 70, 140 ])
    with(good.except(:reserved))
    expect(described_class.check!).to be(true)
  end

  {
    "a posture missing" => [ ->(g) { g[:postures].delete(:private) }, /exactly public, protected, private/ ],
    "pools overlapping" => [ ->(g) { g[:postures][:private][:pool] = "10.27.192.0/20" }, /pools overlap/ ],
    "VLAN IDs overlapping" => [ ->(g) { g[:postures][:private][:vlans] = "2750-2760" }, /VLAN IDs overlap/ ],
    "a pool that isn't a /20" => [ ->(g) { g[:postures][:private][:pool] = "10.29.192.0/24" }, %r{pool: an IPv4 /20} ],
    "a pool off its boundary" => [ ->(g) { g[:postures][:private][:pool] = "10.29.193.0/20" }, /isn't on a \/20 boundary \(10.29.192.0\/20\)/ ],
    "an IPv6 pool" => [ ->(g) { g[:postures][:private][:pool] = "fd00::/20" }, %r{pool: an IPv4 /20} ],
    "a backwards range" => [ ->(g) { g[:postures][:private][:vlans] = "2999-2901" }, /vlans: first-last/ ],
    "a range with no end" => [ ->(g) { g[:postures][:private][:vlans] = "2901-" }, /vlans: first-last/ ],
    "a single VLAN" => [ ->(g) { g[:postures][:private][:vlans] = "2901" }, /vlans: first-last/ ],
    "a bad parent" => [ ->(g) { g[:postures][:private][:parent] = "IGB 3" }, /parent: an OPNsense device/ ],
    "a bad vSwitch" => [ ->(g) { g[:postures][:private][:vswitch] = "v switch" }, /vswitch: an ESXi vSwitch/ ],
    "a missing setting" => [ ->(g) { g[:postures][:private].delete(:vswitch) }, /config\/console.yml tenants.private: key not found/ ],
    "a pool over a legacy /24" => [ ->(g) { g[:postures][:protected][:pool] = "10.27.0.0/20" }, %r{takes in reserved 10.27.0.0/24} ],
    "a pool over a reserved /24" => [ ->(g) { g[:postures][:protected][:pool] = "10.27.64.0/20" }, %r{takes in reserved 10.27.70.0/24} ],
    "a range over a reserved VLAN" => [ ->(g) { g[:postures][:protected][:vlans] = "100-199" }, /take in reserved VLAN 140/ ]
  }.each do |what, (change, message)|
    it "refuses #{what}" do
      g = good.deep_dup
      change.(g)
      with(g)
      expect { described_class.check! }.to raise_error(ArgumentError, message)
    end
  end

  it "refuses a leftover projects: list, a console_vm or imported_instances not keyed by a tenant's key (TENANT-RENAME)" do
    shipped = Rails.configuration.x.console
    expect(described_class.check_config!).to be(true)
    expect { described_class.check_config!(shipped.merge(projects: %w[fleet])) }.to raise_error(ArgumentError, /projects: is gone/)
    expect { described_class.check_config!(shipped.merge(console_vm: { project: "platform", name: "console" })) }.to raise_error(ArgumentError, /console_vm: \{ tenant: <a tenant's key, legacy\/<name> or <name>>/)
    expect { described_class.check_config!(shipped.merge(deleted_legacy_tenants: %w[fleet web])) }
      .to raise_error(ArgumentError, "config/console.yml deleted_legacy_tenants: web isn't a legacy tenant's name")
    expect(described_class.check_config!(shipped.merge(deleted_legacy_tenants: %w[fleet]))).to be(true)
    expect { described_class.check_config!(shipped.merge(imported_instances: { platform: %w[lb], "Legacy/x": %w[y] })) }
      .to raise_error(ArgumentError, "config/console.yml imported_instances: Legacy/x isn't a tenant's key")
  end

  # Each layout is built here, never read from main's tf-config: the owner deletes legacy roots through the console, so a
  # spec that read them would break on the next deletion (as it did on shadetree's, change #24).
  it "warns of each current legacy tenant with no root folder where the repository is checked out, never refusing boot" do
    none = { deleted_legacy_tenants: [] }
    allow(Rails.logger).to receive(:warn)
    Dir.mktmpdir do |dir|
      repo = Pathname(dir)
      expect(described_class.check_roots!(repo:, console: none)).to eq([]) # no tf-config: the web image
      Tenant::LEGACY_NAMES.each { FileUtils.mkdir_p(repo.join("tf-config/projects", _1)) }
      expect(described_class.check_roots!(repo:, console: none)).to eq([])
      expect(Rails.logger).not_to have_received(:warn)
      FileUtils.rm_rf(repo.join("tf-config/projects/platform"))
      expect(described_class.check_roots!(repo:, console: none)).to eq(%w[platform])
      expect(Rails.logger).to have_received(:warn).with("legacy tenant platform has no root folder in this checkout (tf-config/projects/platform): deleted on main?")
      # Deleted in config/console.yml or marked deleted: not warned of.
      expect(described_class.check_roots!(repo:, console: { deleted_legacy_tenants: %w[platform] })).to eq([])
      Tenant.find_by!(key: "legacy/platform").update!(deleted_at: Time.current)
      expect(described_class.check_roots!(repo:, console: none)).to eq([])
      FileUtils.rm_rf(repo.join("tf-config/projects")) # every legacy root deleted from main: it still boots
      expect(described_class.check_roots!(repo:, console: none)).to eq(%w[fleet homealert shadetree])
    end
    allow(Tenant).to receive(:table_exists?).and_raise(ActiveRecord::ConnectionNotEstablished)
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "tf-config"))
      expect(described_class.check_roots!(repo: Pathname(dir))).to eq([])
    end
  end

  # LEGACY-TENANT-DELETE: a new database is seeded with the legacy roots still on main, once; a deleted legacy tenant
  # keeps its row, marked deleted, and is never made again or refused at boot.
  it "seeds the legacy tenants whose roots are on main, once, never making a deleted one again" do
    expect(Tenant::LEGACY_NAMES).to eq(%w[homealert fleet shadetree platform]) # the four former projects, deleted or not
    allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(deleted_legacy_tenants: []))
    Dir.mktmpdir do |dir|
      repo = Pathname(dir)
      expect(Tenant.legacy_names(repo:)).to eq(Tenant::LEGACY_NAMES) # no tf-config: the image
      %w[homealert shadetree].each { FileUtils.mkdir_p(repo.join("tf-config/projects", _1)) }
      expect(Tenant.legacy_names(repo:)).to eq(%w[homealert shadetree])
      expect(Tenant.legacy_names(repo:, console: { deleted_legacy_tenants: %w[shadetree] })).to eq(%w[homealert])
      expect(Tenant.legacy_names(repo: Pathname("/nonexistent"), console: { deleted_legacy_tenants: %w[fleet] })).to eq(%w[homealert shadetree platform]) # the image

      expect(Tenant.ensure_legacy!).to eq([]) # the suite's database has its rows
      Tenant.where(legacy: true).delete_all
      expect(Tenant.ensure_legacy!(Tenant.legacy_names(repo:)).map(&:key)).to eq(%w[legacy/homealert legacy/shadetree])
      Tenant.find_by!(key: "legacy/homealert").update!(deleted_at: Time.current)
      expect(Tenant.ensure_legacy!(Tenant::LEGACY_NAMES)).to eq([])
      expect(Tenant.legacy_row!("homealert").deleted_at).to be_present
      expect(described_class.check_rows!(tasks: [], repo:)).to be(true)

      Tenant.where(legacy: true).delete_all
      expect { described_class.check_rows!(tasks: [], repo:) }.to raise_error(ArgumentError, /no legacy tenants/)
      FileUtils.rm_rf(repo.join("tf-config/projects"))
      FileUtils.mkdir_p(repo.join("tf-config/projects/network"))
      expect(described_class.check_rows!(tasks: [], repo:)).to be(true) # every legacy root deleted from main: nothing to seed
    end
  end

  # The image (no tf-config/) with no deletions in config/console.yml: every legacy tenant is one to seed. Main's own
  # checkout isn't read, since it may hold no legacy root at all.
  it "refuses to boot on a database with no legacy tenants, except for a rake task" do
    allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(deleted_legacy_tenants: []))
    image = Pathname("/nonexistent")
    expect(described_class.check_rows!(repo: image)).to be(true)
    Tenant.where(legacy: true).delete_all
    expect { described_class.check_rows!(tasks: [], repo: image) }.to raise_error(ArgumentError, /no legacy tenants: run bin\/rails db:seed/)
    expect(described_class.check_rows!(tasks: %w[db:prepare], repo: image)).to be(true)
    expect(described_class.check_rows!(tasks: %w[tailwindcss:build], repo: image)).to be(true)
    allow(Tenant).to receive(:table_exists?).and_raise(ActiveRecord::NoDatabaseError)
    expect(described_class.check_rows!(tasks: [], repo: image)).to be(true)
  end
end
