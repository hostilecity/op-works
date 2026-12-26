require "rails_helper"

# The Tenants list (TENANTS-LIST-V2, FR-S.7, FR-S.6; mockup tenants-v2.html): a row's parts, its one status in order of
# what presses most, the filters, and the tenants and instances that have nothing to show yet.
#
# TENANTS_DUMPS=<folder> saves pages as they render, for the pull request's screenshots.
RSpec.describe "Tenants list", :signed_in, type: :request do
  before { state_bucket!(actor: operator) }

  def page = Nokogiri::HTML(response.body)

  def text(css) = page.at_css(css)&.text&.squish

  def dump(name) = ENV["TENANTS_DUMPS"] && File.write(File.join(ENV["TENANTS_DUMPS"], "#{name}.html"), response.body)

  def vm(name, tenant: "shop", cpus: 2, gb: 4, disk: 40, network: "tenant", **attributes)
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", num_cpus: cpus, memory_mb: gb && (gb * 1024), disk_gb: disk,
                     network:, dns_name: "#{name}.example.net", observed_at: 1.hour.ago, **attributes)
  end

  VLANS = { "public" => [ 2801, "10.28.192" ], "protected" => [ 2701, "10.27.192" ], "private" => [ 2901, "10.29.192" ] }.freeze # rubocop:disable Lint/ConstantDefinitionInBlock, RSpec/LeakyConstantDeclaration

  def tenant!(name, posture: "public", nth: 0, state: "ready", **attributes)
    vlan, net = VLANS.fetch(posture)
    new_tenant!(name, posture:, vlan_id: vlan + nth, subnet: "#{net}.#{nth * 16}/28", state:, root_written: state == "ready", interface_identifier: ("opt#{vlan + nth}" if state == "ready"), **attributes)
  end

  def change!(root: "shop", kind: "resize", state: "waiting_for_approval", name: "db-1", files: [ { "write" => { "name" => name } } ], **attributes)
    ChangeRequest.new(root:, title: "Resize #{name}", kind:, state:, files:, **ChangeRequest.requested_by(operator), **attributes).tap do |change|
      change.valid?
      change.target_path = attributes[:target_path] || change.target_path || Generated::Writer.path_for(root, name)
      change.save!(validate: false)
    end
  end

  def services!(name, tenant, services, state: "generated") = InstanceService.create!(tenant:, name:, state:, services:, commit_sha: "a" * 40, synced_at: Time.current)

  def tunnel(**hosts) = { "cloudflare_tunnel" => { "routes" => hosts.map { |host, name| { "hostname" => host.to_s, "vm" => name, "port" => 443, "scheme" => "https" } } } }

  def names = page.css(".tl .who strong").map { _1.text.squish }

  # A row as read: { who:, instances:, places:, reserved:, public:, status: }.
  def row(name)
    li = page.css(".tl .tn").find { _1.at_css(".who strong").text.squish == name } or return
    said = ->(css) { li.at_css(css)&.text&.squish }
    { who: said.(".who small"), instances: [ said.(".n"), said.(".ins small") ], places: li.at_css(".slots")&.[]("aria-label"), reserved: li.css(".use b, .use .none").map { _1.text.squish }, public: li.css(".pubs a, .pubs small, .pubs .none").map { _1.text.squish },
      status: [ li.at_css(".stt")["class"].delete_prefix("stt "), said.(".stt"), li.at_css(".stt")["href"] ] }
  end

  def blocks(name) = page.css(".tl .tn").find { _1.at_css(".who strong").text.squish == name }.css(".slots i").map { _1["class"].presence || "-" }.join

  # As Overview and Settings count them (QA-VOLUME-CAPACITY).
  it "counts a tenant's volumes in its disk, attached or not, there and on its Room card" do
    tenant!("shop")
    tenant!("media", nth: 1)
    vm("db-1", disk: 40)
    { "data" => [ "shop", 100, 80 ], "old" => [ "shop", nil, 10 ], "film" => [ "media", 500, 500 ] }.each do |name, (tenant, declared_gb, recorded_gb)|
      Volume.create!(tenant:, name:, address: "vsphere_virtual_disk.#{name}", path: "volumes/x/#{name}.vmdk", declared_gb:, recorded_gb:, instance_name: ("db-1" if name == "data"), observed_at: Time.current)
    end
    get tenants_path
    expect(row("shop")[:reserved]).to eq([ "2", "4 GB", "150 GB" ])
    expect(row("media")[:reserved]).to eq([ "—", "—", "500 GB" ])
    get tenant_path("shop")
    expect(page.at_css("[aria-labelledby=room_heading] .use").text.squish).to include("150 GB")
    expect(Capacity.new.usage.last.reserved).to eq(650)
  end

  it "is as drawn: what each tenant is, its places, what it reserves, what is public and one status" do
    Tenant.where(legacy: true).delete_all
    tenant!("shop")
    tenant!("payments", posture: "protected")
    tenant!("analytics", nth: 1)
    tenant!("identity", posture: "private")
    tenant!("build", posture: "protected", nth: 1)
    tenant!("media", nth: 2, state: "creating")
    { "web-1" => [ 2, 4, 60 ], "web-2" => [ 2, 4, 60 ], "db-1" => [ 4, 8, 180 ], "cache-1" => [ 2, 4, 40 ], "worker-1" => [ 4, 8, 80 ] }.each { |name, (cpus, gb, disk)| vm(name, cpus:, gb:, disk:) }
    { "ledger-1" => [ 2, 4, 60 ], "ledger-db" => [ 6, 16, 260 ], "queue-1" => [ 2, 4, 40 ] }.each { |name, (cpus, gb, disk)| vm(name, tenant: "payments", cpus:, gb:, disk:) }
    vm("stats-1", tenant: "analytics", disk: 60)
    vm("stats-db", tenant: "analytics", cpus: 4, gb: 8, disk: 180, power_state: "off")
    vm("auth-1", tenant: "identity")
    vm("auth-db", tenant: "identity")
    %w[runner-1 runner-2 runner-3 runner-4 runner-5 cache-2 mirror-1 scan-1 lab-1 lab-2 lab-3].each { |name| vm(name, tenant: "build", power_state: name == "lab-2" ? "off" : "on") }
    services!("web-1", "shop", tunnel("shop.example.com": "web-1", "api.example.com": "web-2", "img.example.com": "web-1", "stats.example.com": "stats-1"))
    services!("stats-db", "analytics", { "postgres" => {}, "backup_agent" => {} })
    BackupCheck.create!(tenant: "analytics", name: "stats-db", kind: "status", state: "failed", checked_at: 8.hours.ago)
    resize = change!

    get tenants_path
    dump("list")
    expect([ text("h1"), text("#tenants_total"), page.at_css("title").text ]).to eq([ "Tenants", "23 instances in 6 isolated networks", "Tenants · Homelab Cloud" ])
    expect(names).to eq(%w[analytics build identity media payments shop])
    expect(page.css(".tl .ico")).to be_empty # the owner's choice, 2026-12-26
    expect(row("shop")).to eq(who: "Public10.28.192.0/28", instances: [ "5", "cache-1, db-1, web-1 and 2 more" ], places: "5 of 13 places used: 5 running", reserved: [ "14", "28 GB", "420 GB" ],
                              public: [ "api.example.com", "and 2 more" ], status: [ "wait", "Approve a change Resize db-1", change_request_path(resize) ])
    expect(row("payments")).to include(who: "Protected10.27.192.0/28", reserved: [ "10", "24 GB", "360 GB" ], public: [ "None" ], status: [ "ok", "Healthy", nil ])
    expect(row("analytics")).to include(instances: [ "2", "1 off stats-1, stats-db" ], places: "2 of 13 places used: 1 running and 1 off", public: [ "stats.example.com" ],
                                        status: [ "bad", "Backup check failed stats-db", instance_path(Instance.find_by!(name: "stats-db"), tab: "postgres", anchor: "backups") ])
    expect(row("build")).to include(status: [ "warn", "Nearly full 2 places left", nil ])
    expect(row("media")).to include(instances: [ "0", "Room for 13" ], places: "0 of 13 places used", reserved: [ "Nothing yet" ], status: [ "run", "Setting up", nil ])
    expect([ blocks("analytics"), blocks("media") ]).to eq([ "ro-----------", "-------------" ])
    expect(page.css(".tn .hit").map { [ _1["href"], _1["aria-label"] ] }.last).to eq([ tenant_path("shop"), "Open shop" ])
    expect(page.css(".segs a").map { _1.text.squish }).to eq(%w[All6 Public3 Protected2 Private1])
    expect(text("#needs_attention")).to eq("Needs attention3")
    expect(page.at_css("main").text).not_to match(/Terraform|VLAN|OPNsense|root/) # its words are about tenants

    get tenants_path(show: "attention")
    dump("attention")
    expect(names).to eq(%w[analytics build shop])
  end

  it "narrows by a search, a posture and Needs attention, together, and says when nothing matches" do
    tenant!("shop")
    tenant!("lab", posture: "private")
    vm("web-1", ipv4: "10.28.192.4")
    vm("bench", tenant: "lab", power_state: "suspended")
    services!("web-1", "shop", tunnel("www.example.com": "web-1"))
    { "SHOP" => %w[shop], "web-1" => %w[shop], "10.28.192.4" => %w[shop], "www.example" => %w[shop], "10.29.192.0/28" => %w[lab], "bench.example.net" => %w[lab] }.each do |q, found|
      get tenants_path(q:)
      expect(names).to eq(found), q
    end
    expect(page.at_css("#tenant_filter")["value"]).to eq("bench.example.net")
    expect(page.css(".segs a").map { _1.text.squish }).to eq(%w[All1 Public0 Protected0 Private1])
    expect(page.css(".segs a").last["href"]).to eq(tenants_path(q: "bench.example.net", posture: "private"))
    get tenants_path(posture: "private", show: "attention")
    expect(names).to eq(%w[lab])
    expect(page.css("#tenant_filters input[type=hidden]").map { [ _1["name"], _1["value"] ] }).to eq([ %w[posture private], %w[show attention] ]) # a search keeps them
    expect(page.css(".tools [aria-current=true]").map { _1.text.squish }).to eq(%w[Private1] + [ "Needs attention1" ])
    expect(page.at_css("#needs_attention")["href"]).to eq(tenants_path(posture: "private"))
    get tenants_path(posture: "bogus", show: "bogus")
    expect(names.size).to eq(6)
    get tenants_path(q: "nowhere")
    dump("no-match")
    expect(text("#no_match")).to eq("Nothing matchesShow all")
  end

  it "says so when there is no tenant, and offers Create tenant" do
    Tenant.delete_all
    get tenants_path
    dump("none")
    expect([ text("#tenants_total"), text("#no_tenants strong") ]).to eq([ "0 instances in 0 isolated networks", "No tenants yet" ])
    expect(page.at_css("#tenant_filters")).to be_nil
    expect(page.at_css("main a.btn[href='#{new_tenant_path}']").text.squish).to eq("Create tenant")
  end

  it "has a legacy tenant as a row with its tag, its old network and no places" do
    tenant!("fleet", posture: "protected")
    vm("sandbox", tenant: "legacy/fleet", network: "protected")
    vm("fleet", tenant: "legacy/fleet") # on the new tenant's network, in the legacy one's root
    vm("edge", tenant: "legacy/homealert", network: "public")
    vm("both", tenant: "legacy/homealert", network: "protected")
    get tenants_path
    dump("legacy")
    expect(text("#tenants_total")).to eq("4 instances in 5 tenants")
    expect(names).to eq([ "fleet", "fleet (Legacy) Legacy", "homealert (Legacy) Legacy", "platform (Legacy) Legacy", "shadetree (Legacy) Legacy" ])
    expect(row("fleet")).to include(instances: [ "1", "fleet" ], places: "1 of 13 places used: 1 running", reserved: [ "Nothing yet" ], status: [ "ok", "Ready", nil ])
    expect(row("fleet (Legacy) Legacy")).to include(who: "Protected10.27.0.0/24", instances: [ "2", "fleet, sandbox" ], places: nil, reserved: [ "4", "8 GB", "80 GB" ], status: [ "ok", "Healthy", nil ])
    expect(row("homealert (Legacy) Legacy")[:who]).to eq("Protected and public")
    expect(row("platform (Legacy) Legacy")).to include(who: "", instances: [ "0", "No instances left" ], status: [ "idle", "Empty It can be deleted", nil ])
    expect(page.css(".tn .hit").map { _1["href"] }.first(2)).to eq([ tenant_path("fleet"), legacy_tenant_path("fleet") ])
    get tenants_path(q: "10.27.0.0")
    expect(names).to eq([ "fleet (Legacy) Legacy", "homealert (Legacy) Legacy" ])
  end

  it "claims nothing of an instance no plan has read, and says what is on its way" do
    tenant!("shop")
    vm("web-1")
    vm("new-1", cpus: nil, gb: nil, disk: nil, network: nil, power_state: nil, observed_at: nil)
    change!(kind: "request", state: "proposing", name: "new-2")
    get tenants_path
    dump("unread")
    expect(row("shop")).to include(instances: [ "3", "1 on the way web-1, new-1, new-2" ], places: "3 of 13 places used: 1 running, 1 not read yet, and 1 on the way", reserved: [ "2", "4 GB", "40 GB" ], status: [ "idle", "Not read yet new-1", nil ])
    Instance.find_by!(name: "web-1").destroy!
    get tenants_path
    expect(row("shop")[:reserved]).to eq([ "Not read yet" ])
  end

  it "leaves out the addresses of a tunnel whose file isn't the console's" do
    tenant!("shop")
    vm("web-1")
    services!("web-1", "shop", tunnel("shop.example.com": "web-1"), state: "edited")
    get tenants_path
    expect(row("shop")[:public]).to eq([ "None" ])
    InstanceService.update_all(state: "generated")
    get tenants_path
    expect(row("shop")[:public]).to eq([ "shop.example.com" ])
  end

  it "counts an instance that is moving as a place in the tenant it goes to, and still in the one it leaves" do
    tenant!("shop")
    tenant!("lab", nth: 1)
    vm("web-1")
    change!(root: "lab", kind: "move", state: "proposing", source_root: "shop", name: "web-1")
    get tenants_path
    expect(row("lab")).to include(instances: [ "1", "1 on the way web-1" ], places: "1 of 13 places used: 1 on the way")
    expect(row("shop")).to include(instances: [ "1", "web-1" ], places: "1 of 13 places used: 1 running")
  end

  it "has a dash for the one size that isn't known, and halves of a GB" do
    tenant!("shop")
    vm("web-1", gb: 0.5, disk: nil)
    get tenants_path
    expect(row("shop")[:reserved]).to eq([ "2", "0.5 GB", "—" ])
  end

  describe "the status" do
    before { tenant!("shop") }

    def status(name = "shop")
      get tenants_path
      row(name)[:status]
    end

    it "is a failure before an approval, and an approval before a warning" do
      web = vm("web-1", power_state: "suspended")
      expect(status).to eq([ "warn", "Suspended web-1", instance_path(web) ])
      vm("web-2", drift: [ { "kind" => "vsphere" } ])
      expect(status).to eq([ "warn", "Suspended web-1 and 1 more", instance_path(web) ])
      one = change!
      expect(status).to eq([ "wait", "Approve a change Resize db-1", change_request_path(one) ])
      change!(name: "db-2")
      expect(status).to eq([ "wait", "Approve 2 changes Resize db-1 and 1 more", tenant_path("shop", tab: "activity") ])
      failed = change!(name: "db-3", state: "failed", merge_sha: "c" * 40, merged_at: 1.hour.ago, approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40)
      expect(status).to eq([ "bad", "Change didn't finish Resize db-3", change_request_path(failed) ])
      change!(name: "db-4", state: "failed", merge_sha: "c" * 40, merged_at: 1.hour.ago, approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40)
      expect(status).to eq([ "bad", "2 changes didn't finish Resize db-3 and 1 more", tenant_path("shop", tab: "activity") ])
    end

    it "is the network's change too, and a move's for both its tenants" do
      tenant!("lab", nth: 1)
      rules = change!(root: "network", kind: "tenant", files: [ { "tenants" => { "tenant" => "lab", "step" => "assign", "entries" => [] } } ])
      expect(status("lab").last).to eq(change_request_path(rules))
      expect(status).to eq([ "ok", "Ready", nil ])
      rules.destroy!
      move = change!(root: "lab", kind: "move", source_root: "shop")
      expect([ status("lab").last, status.last ]).to eq([ change_request_path(move) ] * 2)
    end

    it "says what a tenant that isn't ready needs" do
      shop = Tenant.find_by!(key: "shop")
      shop.update_columns(state: "awaiting_assignment")
      expect(status).to eq([ "wait", "Waiting for you Assign its interface", tenant_path("shop", anchor: "assign") ])
      expect(page.at_css("main a.btn")).to be_nil
      expect(text("#create_tenant_refused")).to eq("Finish creating shop first")
      removal = tenant_change!(step: "drop", state: "proposing")
      shop.update_columns(state: "deleting", delete_change_request_id: removal.id)
      expect(status).to eq([ "run", "Deleting", nil ])
      expect(text("#create_tenant_refused")).to eq("Finish deleting shop first")
      removal.update_columns(state: "superseded")
      shop.update_columns(state: "ready", root_written: false)
      expect(status).to eq([ "warn", "Not ready yet Prepare it for instances", tenant_path("shop", anchor: "root_heading") ])
      Integration.for("state_bucket").update_columns(settings: {})
      get tenants_path
      expect(text("#create_tenant_refused")).to eq("Set up the state bucket first")
      open = change!(root: "network", kind: "tenant", target_path: Generated::TenantsFile::PATH, files: [ { "tenants" => { "tenant" => "gone", "step" => "create", "entries" => [] } } ])
      get tenants_path
      expect(text("#create_tenant_refused")).to eq("Finish change ##{open.id} first")
    end

    def tenant_change!(step:, state:, **) = change!(root: "network", kind: "tenant", state:, files: [ { "tenants" => { "tenant" => "shop", "step" => step, "entries" => [] } } ], **)

    def assignment!(state, job_type: "tenant_assign", step: "assign")
      Run.create!(job_type:, parameters: { "tenant" => "shop", "step" => step }, root: "shop", state:, **(state == "running" ? { heartbeat_at: Time.current } : { failure_reason: "error", finished_at: Time.current }), **Run.starter_columns(operator))
    end

    def attention = text("#needs_attention")[/\d+/].to_i

    it "is what its setting up waits for, before Setting up" do
      shop = Tenant.find_by!(key: "shop")
      made = tenant_change!(step: "create", state: "applied", merge_sha: "c" * 40, merged_at: 1.hour.ago)
      shop.update_columns(state: "creating", interface_identifier: nil, change_request_id: made.id)
      expect(status).to eq([ "run", "Setting up", nil ])
      expect(attention).to eq(0)
      run = assignment!("failed")
      expect(status).to eq([ "bad", "Setting up stopped Try its interface again", tenant_path("shop", anchor: "assign") ])
      expect(attention).to eq(1)
      get tenant_path("shop")
      expect(page.at_css("form#assign button[value=assign]").text).to eq("Try again") # where it leads
      run.update_columns(state: "running", failure_reason: nil, finished_at: nil, heartbeat_at: Time.current)
      expect(status).to eq([ "run", "Setting up", nil ])
      shop.update_columns(state: "awaiting_assignment")
      expect(status).to eq([ "run", "Setting up", nil ]) # the worker is checking the hand step
      run.update_columns(state: "failed", failure_reason: "error", finished_at: Time.current)
      expect(status).to eq([ "wait", "Waiting for you Assign its interface", tenant_path("shop", anchor: "assign") ])
      run.update_columns(state: "succeeded", failure_reason: nil)
      rules = tenant_change!(step: "assign", state: "waiting_for_approval")
      shop.update_columns(state: "creating", assign_change_request_id: rules.id)
      expect(status.first).to eq("wait")
      expect(status.last).to eq(change_request_path(rules))
      rules.update_columns(state: "proposing")
      expect(status).to eq([ "run", "Setting up", nil ]) # nothing stopped: its plan is still being made
      rules.update_columns(state: "failed", pr_number: 7, approved_at: 1.hour.ago)
      expect(status).to eq([ "bad", "Change didn't finish #{ChangeTitle.new(rules).now}", change_request_path(rules) ]) # it can be planned again
      get tenant_path("shop")
      expect(page.at_css("#request_refused a")["href"]).to eq(change_request_path(rules))
      rules.update_columns(state: "rejected")
      expect(status).to eq([ "wait", "Waiting for you Its setup stopped: clear it", tenant_path("shop", tab: "settings", anchor: "delete") ])
      get tenant_path("shop", tab: "settings")
      expect(text("#delete_heading")).to eq("Clear tenant shop")
    end

    it "is Setting up while a ready tenant's root is being written" do
      shop = Tenant.find_by!(key: "shop")
      root = change!(root: "shop", kind: "tenant_root", state: "applying", title: "Write shop's root", approved_plan_hash: "h")
      shop.update_columns(state: "ready", root_written: false, root_change_request_id: root.id)
      expect(status).to eq([ "run", "Setting up", nil ])
    end

    it "is what its deletion waits for, before Deleting" do
      shop = Tenant.find_by!(key: "shop")
      removal = tenant_change!(step: "drop", state: "waiting_for_approval")
      shop.update_columns(state: "deleting", delete_change_request_id: removal.id)
      expect(status.last).to eq(change_request_path(removal))
      removal.update_columns(state: "rejected")
      expect(status).to eq([ "wait", "Waiting for you Continue deleting it", tenant_path("shop", tab: "settings", anchor: "delete") ])
      removal.update_columns(state: "failed", merge_sha: "c" * 40, merged_at: 1.hour.ago, approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40)
      expect(status).to eq([ "bad", "Change didn't finish #{ChangeTitle.new(removal).now}", change_request_path(removal) ])

      removal.update_columns(state: "applied", files: [ { "tenants" => { "tenant" => "shop", "step" => "drop", "entries" => [ { "tenant" => "shop", "interface" => nil } ] } } ])
      run = assignment!("running", job_type: "tenant_unassign", step: "unassign")
      expect(status).to eq([ "run", "Deleting", nil ])
      run.update_columns(state: "failed", failure_reason: "error", finished_at: Time.current)
      expect(status).to eq([ "wait", "Waiting for you Continue deleting it", tenant_path("shop", tab: "settings", anchor: "delete") ])
      shop.update_columns(note: "The key may not. Unassign t_shop by hand.")
      expect(status).to eq([ "wait", "Waiting for you Unassign its interface", tenant_path("shop", tab: "settings", anchor: "delete") ])
      expect(attention).to eq(1)
      get tenant_path("shop", tab: "settings")
      expect(page.at_css("#delete form[action='#{unassigned_tenant_path('shop')}'] button").text).to eq("I've unassigned t_shop")
    end

    it "is the change that takes its last rule away too, waiting or failed" do
      vm("web-1")
      rules = change!(root: "network", kind: "access", target_path: Generated::TenantAccessFile.path_for("shop"), files: [ { "delete" => Generated::TenantAccessFile.path_for("shop") } ])
      expect(status.values_at(0, 2)).to eq([ "wait", change_request_path(rules) ])
      rules.update_columns(state: "failed", merge_sha: "c" * 40, merged_at: 1.hour.ago, approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40)
      expect(status.values_at(0, 2)).to eq([ "bad", change_request_path(rules) ])
      expect(attention).to eq(1)
      expect(ChangePage.new(rules).tenant).to eq("shop")
    end

    it "says how old an old reading is, before anything it would claim" do
      vm("web-1", observed_at: 9.days.ago - 1.hour)
      expect(status).to eq([ "warn", "Last read 9 days ago web-1", nil ])
      expect(attention).to eq(1)
      vm("web-2", observed_at: 4.days.ago, power_state: "off")
      vm("web-3")
      expect(status).to eq([ "warn", "Last read 9 days ago web-1 and 1 more", nil ])
      Instance.where(name: %w[web-1 web-2]).update_all(observed_at: 2.days.ago)
      expect(status).to eq([ "ok", "Healthy", nil ])
    end

    it "is a failed backup check even of an instance no plan has read, and no claim about its power" do
      new = vm("new-1", power_state: nil, in_state: false, observed_at: nil)
      expect(status).to eq([ "idle", "Not read yet new-1", nil ])
      services!("new-1", "shop", { "postgres" => {}, "backup_agent" => {} })
      BackupCheck.create!(tenant: "shop", name: "new-1", kind: "status", state: "failed", checked_at: 1.hour.ago)
      expect(status).to eq([ "bad", "Backup check failed new-1", instance_path(new, tab: "postgres", anchor: "backups") ])
      expect(attention).to eq(1)
    end

    it "says when it is full, and when all of it is off" do
      vm("web-1", power_state: "off")
      expect(status).to eq([ "idle", "All off", nil ])
      11.times { |i| vm("web-#{i + 2}") }
      expect(status).to eq([ "warn", "Nearly full 1 place left", nil ])
      vm("web-13")
      expect(status).to eq([ "warn", "Full No places left", nil ])
      expect(blocks("shop")).to eq("o" + ("r" * 12))
    end
  end

  it "is read in as many queries however many tenants, instances, changes and addresses there are" do
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/) }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get tenants_path }
      queries
    end
    fill = lambda do |n|
      key = "shop-#{n}"
      tenant!(key, nth: n)
      2.times { |i| vm("#{key}-#{i}", tenant: key) }
      services!("#{key}-0", key, tunnel("#{key}.example.com": "#{key}-1"))
      change!(root: key, name: "#{key}-0")
      change!(root: key, name: "#{key}-1", state: "failed", merge_sha: "c" * 40, merged_at: 1.hour.ago, approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40)
      change!(root: key, kind: "request", state: "proposing", name: "#{key}-2")
    end
    fill.(1)
    count.call # what is read once per process
    few = count.call
    (2..6).each(&fill)
    expect(count.call).to eq(few)
    expect(names.size).to eq(10)
  end

  it "has the room left in each posture on Create tenant" do
    tenant!("shop")
    get new_tenant_path
    dump("create")
    expect(%w[public protected private].map { text("#room_#{_1}") }).to eq([ "98 of 99 networks left", "99 of 99 networks left", "99 of 99 networks left" ])
  end
end
