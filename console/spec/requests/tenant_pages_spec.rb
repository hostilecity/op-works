require "rails_helper"

# A tenant's page, and Create tenant (PROJECT-PAGES, TENANT-RENAME, FR-6.7, FR-S.7, FR-1.2; mockups tenants.html, tenant.html,
# tenant-legacy.html, tenant-access/activity/backups.html): the list with new and legacy tenants, each tab of a new and a
# legacy tenant, a new tenant and a legacy tenant of one name, the old /projects paths, and Create tenant by name.
RSpec.describe "Tenants", :signed_in, type: :request do
  # Create tenant and Write its root need the state bucket's tenants/ prefix (TENANT-CREATE).
  before { state_bucket!(actor: operator) }

  def page = Nokogiri::HTML(response.body)

  def text = page.text.squish

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def vm(name, tenant: "legacy/fleet", network: "protected", **attributes)
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40,
                     network:, dns_name: "#{name}-vm.hostilecity.net", observed_at: 1.hour.ago, **attributes)
  end

  def tenant(name = "fleet", posture: "protected", vlan: 2701, subnet: "10.27.192.0/28", state: "ready", **attributes)
    new_tenant!(name, posture:, vlan_id: vlan, subnet:, state:, interface_identifier: ("opt9" if state == "ready"), **attributes)
  end

  # Saved without the file checks, which other specs cover: these only need the rows the page reads.
  def change(root: "network", kind: "tenant", state: "applied", files: [ {} ], merged: true, target_path: nil, **attributes)
    ChangeRequest.new(root:, title: "#{kind} change", kind:, state:, files:, merge_sha: ("d" * 40 if merged), merged_at: (2.days.ago if merged),
                      **ChangeRequest.requested_by(operator), **attributes).tap do |change|
      change.valid?
      change.target_path = target_path if target_path
      change.save!(validate: false)
    end
  end

  def access(name, exposures: {}, grants: [], egress: [], network: "tenant", tenant: "fleet")
    change(kind: "access", target_path: Generated::AccessFile.path_for(name), files: [ { "access" => { "name" => name, "state" => { "network" => network, "tenant" => tenant, "host" => "#{name}-vm.hostilecity.net",
                                                                                  "exposures" => exposures, "grants" => grants, "egress" => egress }.compact } } ])
  end

  def tenant_files(name, step = "create") = [ { "tenants" => { "tenant" => name, "step" => step, "entries" => [ { "tenant" => name } ] } } ]

  # A Settings tab's facts.
  def facts(path)
    get path
    page.css(".kv dt").to_h { [ _1.text, _1.next_element.text.squish ] }
  end

  # Under the name: its network, addresses and state.
  def place = page.at_css(".top p").text.squish

  # The one banner: [ kind, title, detail, where it leads ].
  def banner = page.at_css(".ask")&.then { [ _1["class"].delete_prefix("ask "), _1.at_css("strong").text, _1.at_css("small")&.text, _1["href"] ] }

  # Who reaches it and what it reaches: [ name, its ports ] each.
  def connections = %w[reached_by reaches].map { |id| page.css("##{id} .pn2").map { |a| [ a.at_css("strong").text, a.at_css(".pt2").text ] } }

  def tabs = page.css("nav.tabs a").map { _1.text.squish }

  def names = page.css(".tn .who strong").map { _1.text.squish }

  # The fourth column: what runs on each, or a legacy tenant's networks; its label shows on a phone only.
  def fourth = page.css(".tn .ce:not(.mono)").map { _1.text.squish.sub(/\A(Runs|Network): /, "") }

  # The list's rows are tenants_list_spec.rb's.
  describe "the list" do
    it "reads the list and a tenant's page in the same number of queries, however many VMs" do
      tenant("fleet", change_request: change(files: tenant_files("fleet")))
      count = lambda do |path|
        queries = 0
        counter = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/) }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get path }
        queries
      end
      vm("one", network: "tenant")
      vm("two")
      paths = [ tenants_path, legacy_tenant_path("fleet"), legacy_tenant_path("fleet", tab: "access"), legacy_tenant_path("fleet", tab: "activity") ]
      few = paths.map { count.(_1) }
      8.times { |i| vm("vm#{i}", network: i.even? ? "tenant" : "protected") }
      expect(paths.map { count.(_1) }).to eq(few)
    end
  end

  describe "a new tenant and a legacy tenant of one name (ADR 0023 point 7)" do
    let!(:made) { change(files: tenant_files("fleet")) }
    let!(:fleet_tenant) { tenant("fleet", change_request: made) }
    let!(:fleet) { vm("fleet", network: "tenant") }
    let!(:sandbox) { vm("sandbox", ipv4: "10.27.0.22") }

    it "shows two pages with the same heading, one tagged Legacy, each linking the other" do
      get tenant_path("fleet")
      expect(response).to have_http_status(:ok)
      expect(page.at_css("h1").text).to eq("fleet")
      expect(page.at_css("title").text).to eq("fleet · Homelab Cloud")
      expect(place).to eq("Protected network, 10.27.192.0/28")
      expect(banner).to be_nil # what waits for him is its root, whose card says so
      expect(page.at_css("#not_the_same").text.squish).to eq("Not the same as fleet (Legacy) Legacy. That's the former project fleet, with its own root in tf-config/projects/fleet.")
      expect(page.at_css("#not_the_same a")["href"]).to eq(legacy_tenant_path("fleet"))
      # Its root isn't written yet (a tenant TENANT-RENAME mapped): no VM can be requested into it.
      expect(page.at_css("button[aria-disabled=true][aria-describedby=request_refused]").text).to eq("Request instance")
      expect(page.at_css("#request_refused").text.squish).to include("Its instance root isn't written yet", "no instance can be requested into it, or moved into it",
                                                                     "backend.tf, providers.tf, variables.tf and its provider lock, with state under tenants/fleet", "Its plan must show no changes")
      expect(page.at_css("#request_refused form")["action"]).to eq(write_tenant_root_path("fleet"))
      expect(page.at_css("#request_refused form button").text).to eq("Write its root")
      # Legacy fleet's VM on its network: listed apart, counted, and holding up its deletion.
      expect(page.at_css(".blank").text.squish).to include("No instances yet", "None in fleet's own root, tf-config/tenants/fleet as its last plan read it.")
      expect(page.at_css("#namesake_vms").text.squish)
        .to eq("On its network: fleet, in the root of fleet (Legacy) Legacy. It counts toward this tenant's 13 addresses, and it moves into its own root with a move from its Settings tab.")
      expect(page.css("#namesake_vms a").map { _1["href"] }).to eq([ instance_path(fleet), legacy_tenant_path("fleet") ])
      expect(page.at_css(".cap").text.squish).to include("1 of 13 places used")
      expect(page.at_css("section#delete")).to be_nil # on Settings
      expect(facts(tenant_path("fleet", tab: "settings")))
        .to eq("Posture" => "Protected", "VLAN" => "2701", "Addresses" => "10.27.192.0/28", "Gateway" => "10.27.192.1", "OPNsense interface" => "t_fleet, opt9",
               "Root" => "tf-config/tenants/fleet (not written yet)", "State" => "tenants/fleet", "Made by" => "Change ##{made.id}, #{made.merged_at.utc.strftime('%-d %b %Y')}")
      expect(page.at_css("section#delete h2").text).to eq("Delete tenant fleet")

      get legacy_tenant_path("fleet")
      expect(response).to have_http_status(:ok)
      expect(page.at_css("h1").text).to eq("fleet")
      expect(page.at_css("title").text).to eq("fleet (Legacy) · Homelab Cloud")
      expect(page.at_css("main #legacy_tag.pill.off").text).to eq("Legacy")
      expect(place).to eq("Legacy On the legacy protected /24")
      expect(page.at_css(".bn").text).to eq("2 instances left")
      # No VM can move yet: tenant fleet's root isn't written, and TENANT-MOVE isn't built.
      expect(page.css("main a.btn")).to be_empty
      expect(page.at_css("button[aria-disabled=true][aria-describedby=move_refused]").text).to eq("Move instances out")
      expect(page.at_css("#move_refused").text.squish).to eq("Move instances out isn't open yet. No new tenant can take its instances yet: create one on Tenants, and move them once it's ready with its root written.")
      expect(page.at_css("a[href^='#{new_vm_request_path}']")).to be_nil
      expect(page.at_css("a[href^='#{new_tenant_path}']")).to be_nil
      why = page.at_css("#legacy_why")
      expect(why.at_css("h2").text).to eq("A legacy tenant takes no new instances")
      expect(why.text.squish).to include("fleet is the former project fleet", "never gets a VLAN", "Request new instances in a new tenant, such as fleet.")
      expect(why.at_css("a")["href"]).to eq(tenant_path("fleet"))
      expect(names).to eq(%w[fleet sandbox])
      expect(fourth).to eq([ "Tenant fleet In its /28", "Legacy protected /24 Move out from Settings" ])
      expect(page.at_css(".tn .ce a")["href"]).to eq(instance_path(sandbox, tab: "settings", anchor: "move_heading"))
      expect(text).to include("sandbox is still on the legacy protected /24", "it gets a new address in that tenant's /28")
      expect(page.at_css("a[href='#{instances_path(tenant: 'legacy/fleet')}']").text).to eq("Open in Instances")
      expect(facts(legacy_tenant_path("fleet", tab: "settings"))).to eq("Addresses" => "Legacy protected /24, 10.27.0.0/24", "Root" => "tf-config/projects/fleet", "State" => "projects/fleet")
      delete = page.at_css("section#delete")
      expect(delete.at_css("h2").text).to eq("Delete legacy tenant fleet")
      expect(delete.at_css("button.btn-danger[aria-disabled=true]").text).to eq("Delete fleet (Legacy)")
      expect(delete.at_css("#legacy_delete_refused").text.squish).to eq("Can't delete now. fleet (Legacy) still has fleet and sandbox: move or retire them first.")
      expect(page.at_css("form[action^='/tenants/fleet']")).to be_nil # no network to assign or delete
    end

    it "opens Move VMs out on the legacy page once the new tenant of its name can take a VM, and says why not otherwise" do
      fleet_tenant.update!(root_written: true)
      get legacy_tenant_path("fleet")
      expect(page.css("main a.btn").map { [ _1.text, _1["href"] ] }).to eq([ [ "Move instances out", instance_path(sandbox, tab: "settings", anchor: "move_heading") ] ])
      expect(page.at_css("#move_refused")).to be_nil
      fleet_tenant.update!(state: "deleting")
      get legacy_tenant_path("fleet")
      expect(page.at_css("#move_refused").text).to include("No new tenant can take its instances yet: create one on Tenants, and move them once it's ready with its root written.")
      expect(page.at_css("#legacy_network_empty")).to be_nil
      Instance.where(tenant: "legacy/fleet").update_all(removed_at: Time.current)
      get legacy_tenant_path("fleet")
      expect(page.at_css("#legacy_network_empty").text).to eq("An empty legacy network can be retired in OPNsense.")
      expect(page.at_css("#move_refused").text).to include("fleet (Legacy) has no instances left to move.")
    end

    it "shows the legacy tenant's Access tab: ports in, grants out and egress, and its VMs on tenant fleet's network" do
      vm("web", tenant: "legacy/shadetree", network: "public")
      tenant("shadetree", posture: "public", vlan: 2801, subnet: "10.28.192.0/28")
      access("sandbox", network: "protected", tenant: nil,
                        exposures: { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } },
                        grants: [ { "id" => "g1", "exposure" => "postgres", "from" => "network", "source" => "protected" },
                                  { "id" => "g2", "exposure" => "postgres", "from" => "tenant", "source" => "shadetree" },
                                  { "id" => "g3", "exposure" => "postgres", "from" => "instance", "source" => "lb", "source_network" => "protected" },
                                  { "id" => "g4", "exposure" => "postgres", "from" => "internet", "wan_port" => 15_432 } ],
                        egress: [ { "id" => "e1", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ])
      access("fleet", exposures: { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } },
                      egress: [ { "id" => "e2", "alias" => "github", "ports" => "443", "protocol" => "TCP" } ])
      access("web", tenant: "shadetree", exposures: { "http" => { "ports" => [ "80" ], "protocol" => "TCP" } },
                    grants: [ { "id" => "g5", "exposure" => "http", "from" => "tenant", "source" => "fleet" },
                              { "id" => "g6", "exposure" => "http", "from" => "instance", "source" => "sandbox", "source_network" => "protected" },
                              { "id" => "g7", "exposure" => "http", "from" => "tenant", "source" => "other" } ])
      change(kind: "access", target_path: Generated::AccessFile.path_for("deleted"), files: [ { "access" => { "name" => "deleted", "state" => nil } } ]) # a file the last change deleted

      get legacy_tenant_path("fleet", tab: "access")
      expect(page.at_css("nav.tabs a[aria-current=page]").text.squish).to eq("Access")
      rows = ->(heading) { page.css("section[aria-labelledby=#{heading}] .tn").map { |row| row.css(".who, .ce, .sta, .why").map { _1.text.squish }.reject(&:empty?) } }
      # ACCESS-PORTS: its VMs' own files read as rules, one per source, read-only.
      expect(rows.("inbound_heading")).to eq([ [ "Legacy protected /24 10.27.0.0/24", "to sandbox · postgres 5432/tcp", "Active" ],
                                                 [ "Tenant shadetree public · 10.28.192.0/28", "to sandbox · postgres 5432/tcp", "Active" ],
                                                 [ "lb retired", "to sandbox · postgres 5432/tcp", "Source gone" ],
                                                 [ "Internet port forwards from WAN", "to sandbox · postgres 5432/tcp, from WAN 15432", "Active" ] ])
      missing = [ "Alias missing", "Not in OPNsense at the last sync: recreate it, or remove this rule." ]
      expect(rows.("outbound_heading")).to eq([ [ "github Alias", "on 443/tcp https", *missing ], [ "smtp_relay Alias", "on 587/tcp smtp", *missing ] ])
      expect(page.css(".tn .mr, #add_inbound")).to be_empty
      expect(page.at_css(".posture-strip")).to be_nil

      get tenant_path("fleet", tab: "access")
      expect(page.at_css("#migration").text.squish).to start_with("These rules are still in fleet's own access file.")
    end

    it "shows the legacy tenant's Activity tab: its newest changes and checks and backups, and how many need you" do
      run = Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", **Run.starter_columns(Audit::SYSTEM))
      waiting = change(root: "legacy/fleet", kind: "resize", state: "waiting_for_approval", merged: false, target_path: "tf-config/projects/fleet/instance_fleet.tf")
      failed = change(root: "legacy/fleet", kind: "resize", state: "failed", target_path: "tf-config/projects/fleet/instance_sandbox.tf")
      grant = access("sandbox", network: "protected", tenant: nil)
      change(root: "legacy/shadetree", kind: "resize", state: "applied", target_path: "tf-config/projects/shadetree/instance_web.tf")
      get legacy_tenant_path("fleet", tab: "activity")
      expect(page.at_css("nav.tabs a[aria-current=page]").text.squish).to eq("Activity2, 2 need you")
      changes = page.css("section[aria-labelledby=changes_heading] .tn")
      expect(changes.map { _1.at_css(".hit")["href"] }).to eq([ grant, failed, waiting ].map { change_request_path(_1) })
      expect(changes.map { _1.at_css(".stt").text.squish }).to eq([ "Done", "Didn't finish See why", "Approve it" ])
      expect(page.css("section[aria-labelledby=runs_heading] .tn").map { [ _1.at_css(".hit")["href"], _1.at_css("strong").text ] }).to eq([ [ run_path(run), "Checked for drift in fleet (Legacy)" ] ])
      expect(page.css("a[href='/activity?tenant=legacy%2Ffleet']").map(&:text)).to eq([ "All of fleet's changes" ])
      expect(page.css("a[href='/activity/other?tenant=legacy%2Ffleet']").map(&:text)).to eq([ "All of fleet's checks and backups" ])

      get tenant_path("fleet", tab: "activity") # the new tenant's own: its tenant change
      expect(page.css("section[aria-labelledby=changes_heading] .tn .hit").pluck("href")).to eq([ change_request_path(made) ])
    end
  end

  describe "a new tenant with VMs in its own root" do
    let!(:made) { change(files: tenant_files("web")) }
    let!(:web_tenant) { tenant("web", posture: "public", vlan: 2801, subnet: "10.28.192.0/28", change_request: made, root_written: true) }
    let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "web" }, root: "web", state: "succeeded", **Run.starter_columns(Audit::SYSTEM)) }
    let!(:api) { vm("api", tenant: "web", network: "tenant") }
    let!(:db) { vm("db", tenant: "web", network: "tenant") }

    before do
      InstanceService.create!(tenant: "web", name: "db", state: "generated", commit_sha: "a" * 40, synced_at: Time.current,
                              services: { "backup_agent" => { "method" => "pg_dump", "interval" => "daily", "at" => "03:00", "databases" => [ "web_production" ] } })
      ServiceCheck.create!(tenant: "web", name: "db", run:, state: "failed", checked_at: 1.hour.ago)
      BackupCheck.create!(tenant: "web", name: "db", kind: "status", state: "ok", summary: "Last dump today.", checked_at: 2.hours.ago)
    end

    it "shows the header, its room and its instances, the most pressing first, with Request VM fixed to the tenant" do
      get tenant_path("web")
      dump("tenant")
      expect(page.css(".tn .ico").size).to eq(2) # only the lists have none
      expect(place).to eq("Public network, 10.28.192.0/28")
      expect(page.at_css("a.btn[href='#{new_vm_request_path(tenant: 'web')}']").text).to eq("Request instance")
      expect(page.at_css("#request_refused, #not_the_same")).to be_nil # ready, and no legacy namesake
      expect(banner).to eq([ "bad", "Services couldn't be checked", "db", instance_path(db, tab: "services") ])
      expect(page.at_css(".cap").text.squish).to include("2 of 13 places used", "4vCPU", "8 GBMemory", "80 GBDisk")
      expect(page.at_css(".cap .slots")["aria-label"]).to eq("2 of 13 places used: 2 running")
      expect(tabs).to eq([ "Instances1, 1 needs you", "Access", "Activity", "Settings" ])
      expect(names).to eq(%w[db api])
      expect(fourth).to eq([ "Backup agent", "Not read yet" ]) # no catalog read: the role's name; api's file hasn't been read
      StoredCatalog.create!(entries: { "backup_agent" => ": not yaml: [" }, commit_sha: "a" * 40, synced_at: Time.current)
      get tenant_path("web")
      expect(fourth).to eq([ "Backup agent", "Not read yet" ]) # nor from one that can't be read
      expect(page.css(".top .mr a").map { [ _1.text, _1["href"] ] }).to eq([ [ "Open in Instances", instances_path(tenant: "web") ],
                                                                            [ "Delete tenant", tenant_path("web", tab: "settings", anchor: "delete") ] ])
    end

    it "names what runs on each instance as the marketplace does, a service's parts left out" do
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
      InstanceService.find_by!(name: "db").update!(services: { "docker" => {}, "postgres" => {}, "backup_agent" => {} })
      InstanceService.create!(tenant: "web", name: "api", state: "none", services: {}, commit_sha: "a" * 40, synced_at: Time.current)
      get tenant_path("web")
      expect(names.zip(fourth)).to eq([ [ "db", "Docker, PostgreSQL" ], [ "api", "Nothing" ] ])
      expect(page.css(".tn .ce .lab").map(&:text)).to eq([ "Runs: ", "Runs: " ])
    end

    it "draws who reaches it and what it reaches from the rules on main, as the Overview does, never one only waiting" do
      tenant("billing", vlan: 2703, subnet: "10.27.192.32/28")
      tenant("reports", vlan: 2704, subnet: "10.27.192.48/28")
      get tenant_path("web")
      expect(connections).to eq([ [], [ [ "The web", "80, 443" ] ] ])
      expect(page.at_css("#reached_by .none").text).to eq("No other tenant")

      host = ->(vm, ports) { { vm => { "host" => "#{vm}.example.net", "ports" => { "app" => { "ports" => ports, "protocol" => "TCP" }, "web" => { "ports" => [ "443" ], "protocol" => "TCP" } } } } }
      rule = ->(id, from, vm, source = nil, target = {}) { { "id" => id, "from" => from, "source" => source, "targets" => [ { "id" => id.sub("r", "t"), "vm" => vm, "port" => "app" }.merge(target) ] }.compact }
      state = { "vms" => host.("api", [ "443", "8443" ]), "rules" => [ rule.("r000001", "tenant", "api", "billing"), rule.("r000002", "internet", "api", nil, { "port" => "web", "wan_port" => 9443 }) ],
                "egress" => [ %w[e000001 GitHub_api 443], %w[e000002 GitHub_api 80], %w[e000003 Mail 587] ].map { |id, name, ports| { "id" => id, "alias" => name, "ports" => ports, "protocol" => "TCP" } } }
      tenant_file!("web", state)
      tenant_file!("billing", { "vms" => host.("ledger", %w[5432 5433 5434 5435]), "rules" => [ rule.("r000001", "tenant", "ledger", "web") ] })
      get tenant_path("web")
      expect(connections).to eq([ [ [ "The internet", "9443" ], [ "billing", "443, 8443" ] ], [ [ "billing", "4 ports" ], [ "The web", "80, 443" ] ] ])
      expect(page.at_css("#reaches .pt2")["title"]).to eq("5432, 5433, 5434, 5435")
      expect(page.at_css("#outside_addresses").then { [ _1.text, _1["href"] ] }).to eq([ "and 2 outside addresses", tenant_path("web", tab: "access", anchor: "outbound_heading") ])
      get tenant_path("billing")
      expect(connections).to eq([ [ [ "web", "4 ports" ] ], [ [ "web", "443, 8443" ] ] ]) # protected: no web of its own

      # A rule that a change only adds isn't there yet.
      ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "waiting_for_approval", pr_number: 74, head_sha: "b" * 40, **ChangeRequest.requested_by(operator),
                            files: [ { "tenant_access" => { "tenant" => "web", "state" => { "tenant" => "web", **state, "rules" => state["rules"] + [ rule.("r000003", "tenant", "api", "reports") ] } } } ])
      get tenant_path("web")
      expect(connections.first.map(&:first)).to eq([ "The internet", "billing" ])
      expect(tabs).to include("Access1, 1 needs you")
    end

    it "says an instance's backups as its status, and counts it, but not one that is only off" do
      BackupCheck.create!(tenant: "web", name: "db", kind: "status", state: "waiting", summary: "No backup yet.", checked_at: 1.minute.ago)
      ServiceCheck.delete_all
      get tenant_path("web")
      expect(banner.first(3)).to eq([ "warn", "Backup waiting", "db" ])
      BackupCheck.create!(tenant: "web", name: "db", kind: "status", state: "problem", summary: "Overdue.", checked_at: Time.current)
      get tenant_path("web")
      expect(banner).to eq([ "bad", "Backup problem", "db", instance_path(db, tab: "postgres", anchor: "backups") ])
      expect(tabs.first).to eq("Instances1, 1 needs you")
      BackupCheck.delete_all
      InstanceService.delete_all
      db.update!(power_state: "off")
      get tenant_path("web")
      expect(banner).to be_nil
      expect(tabs.first).to eq("Instances")
      expect(page.at_css(".cap").text.squish).to include("1 off")
    end

    it "leads with a change that didn't finish, counts those that need you, and refuses Request VM on a full tenant" do
      change(root: "web", kind: "resize", state: "waiting_for_approval", merged: false, target_path: "tf-config/tenants/web/instance_api.tf")
      failed = change(root: "web", kind: "resize", state: "failed", target_path: "tf-config/tenants/web/instance_db.tf")
      allow_any_instance_of(Tenant).to receive(:vm_count).and_return(Tenants::VM_ADDRESSES)
      get tenant_path("web")
      expect(banner).to eq([ "bad", "Change didn't finish", "Resize db", change_request_path(failed) ])
      expect(tabs).to eq([ "Instances", "Access", "Activity2, 2 need you", "Settings" ])
      expect(page.at_css("button[aria-disabled=true][aria-describedby=request_refused]").text).to eq("Request instance")
      expect(page.at_css("#request_refused").text).to eq("Full: retire an instance to request another.")
    end

    it "offers to write its root though it is full, on every tab" do
      web_tenant.update!(root_written: false)
      allow_any_instance_of(Tenant).to receive(:vm_count).and_return(Tenants::VM_ADDRESSES)
      TenantPage::TABS.each_key do |tab|
        get tenant_path("web", tab:)
        expect(page.css("#request_refused").map { _1.at_css("h2").text }).to eq([ "Its instance root isn't written yet" ])
        expect(page.at_css("#request_refused form")["action"]).to eq(write_tenant_root_path("web"))
      end
    end

    it "shows the ports that main opens to the internet, whatever an open change adds, edits or removes" do
      vms = { "api" => { "host" => "api.example.net", "ports" => %w[a b].zip(%w[443 444]).to_h { |name, port| [ name, { "ports" => [ port ], "protocol" => "TCP" } ] } } }
      open_to = ->(*targets) { [ { "id" => "r000001", "from" => "internet", "targets" => targets.map { |id, port, wan| { "id" => id, "vm" => "api", "port" => port, "wan_port" => wan } } } ] }
      tenant_file!("web", { "vms" => vms, "rules" => open_to.([ "t000001", "a", 8443 ]) })
      pending = ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "waiting_for_approval", pr_number: 74, head_sha: "b" * 40, **ChangeRequest.requested_by(operator),
                                      files: [ { "tenant_access" => { "tenant" => "web", "state" => { "tenant" => "web", "vms" => vms, "rules" => [], "egress" => [] } } } ])
      { "added" => [ [ "t000001", "a", 8443 ], [ "t000002", "b", 9443 ] ], "edited" => [ [ "t000001", "a", 9999 ] ], "replaced" => [ [ "t000002", "b", 9443 ] ] }.each do |what, targets|
        pending.files.first["tenant_access"]["state"]["rules"] = open_to.(*targets)
        pending.save!
        get tenant_path("web")
        expect(connections.first).to eq([ [ "The internet", "8443" ] ]), what
      end
    end

    it "shows its public addresses" do
      InstanceService.create!(tenant: "web", name: "api", state: "generated", commit_sha: "a" * 40, synced_at: Time.current, services: { "cloudflare_tunnel" => {} })
      allow(HostnameUse).to receive(:targets).and_return({ "www.example.net" => "api" })
      get tenant_path("web")
      expect(page.css(".cap .pubs a").map { _1["href"] }).to eq([ "https://www.example.net" ])
    end
  end

  describe "a creating tenant" do
    let!(:first) { change(state: "waiting_for_approval", files: tenant_files("ci"), merged: false) }
    let!(:ci) { tenant("ci", posture: "private", vlan: 2901, subnet: "10.29.192.0/28", state: "creating", change_request: first) }

    it "refuses Request VM with why and the change, and leaves the rail out" do
      get tenant_path("ci")
      expect(place).to eq("Private network, 10.29.192.0/28, waiting for you")
      expect(banner.values_at(0, 1, 3)).to eq([ "wait", "Approve a change", change_request_path(first) ])
      expect(page.at_css("a[href^='#{new_vm_request_path}']")).to be_nil
      expect(page.at_css("button[aria-disabled=true]").text).to eq("Request instance")
      callout = page.at_css("#request_refused").text.squish
      expect(callout).to include("Request instance opens when tenant ci is ready", "Its first change, for its port group and VLAN device, is change ##{first.id} (waiting for approval).")
      expect(page.at_css("#connections_heading, #room_heading")).to be_nil # nothing to show of them yet
      expect(text).to include("Once the tenant is ready and its root written, an instance requested here takes the next free address in 10.29.192.0/28.")
      expect(facts(tenant_path("ci", tab: "settings"))).to include("Change" => "Change ##{first.id}, opened #{first.created_at.utc.strftime('%-d %b %H:%M UTC')}", "OPNsense interface" => "Not assigned")
      expect(page.at_css("section#delete h2").text).to eq("Clear tenant ci")

      first.update!(state: "applied", merge_sha: "e" * 40, merged_at: Time.current)
      get tenant_path("ci")
      expect(place).to eq("Private network, 10.29.192.0/28, creating")
      expect(page.at_css("#request_refused").text.squish).to include("The worker is assigning the OPNsense interface", "change ##{first.id} (applied)")

      second = change(state: "proposing", files: tenant_files("ci", "assign"), merged: false)
      ci.update!(assign_change_request: second, interface_identifier: "opt12")
      get tenant_path("ci")
      expect(page.at_css("#request_refused").text.squish).to include("Its second change, for DHCP, the alias and the rules, is change ##{second.id} (proposing).")
    end

    it "says the assignment waits for the owner, and a deletion under way" do
      ci.update!(state: "awaiting_assignment", vlan_device: "vlan03", note: "OPNsense refused: no privilege.")
      get tenant_path("ci")
      expect(place).to end_with("waiting for you")
      expect(page.at_css("#request_refused").text.squish).to include("assign the VLAN device vlan03 with description t_ci and address 10.29.192.1/28",
                                                                    "OPNsense refused: no privilege.")
      first.update!(state: "applied")
      ci.update!(state: "deleting", note: nil)
      get tenant_path("ci")
      expect(place).to end_with("deleting")
      expect(page.at_css("#request_refused").text.squish).to include("Tenant ci is being deleted")
      expect(page.at_css("#request_refused a[href='#{tenant_path('ci', tab: 'settings', anchor: 'delete')}']")).to be_present
      dropping = change(state: "proposing", files: tenant_files("ci", "drop"), merged: false)
      ci.update!(delete_change_request: dropping)
      get tenant_path("ci")
      expect(page.at_css("#request_refused a[href='#{change_request_path(dropping)}']").text).to eq("change ##{dropping.id}")
    end

    it "refuses the request form by its address, with the reason before the form" do
      get new_vm_request_path(tenant: "ci")
      follow_redirect!
      alert = page.at_css("#tenant_refused[role=alert]")
      expect(alert.text.squish).to include("ci isn't ready yet (creating)")
      expect(alert.at_css("a")["href"]).to eq(tenant_path("ci"))
      expect(page.at_css("select#vm_request_tenant")).to be_present
    end
  end

  it "says what a stopped deletion waits for when it can't go on, and offers to once it can" do
    old = tenant("old", state: "deleting", interface_identifier: "opt9")
    mail = tenant("mail", vlan: 2702, subnet: "10.27.192.16/28", state: "creating")
    get tenant_path("old", tab: "settings")
    expect(banner).to eq([ "warn", "Waiting for tenant mail", "Tenant mail is being created: one tenant at a time.", nil ])
    expect(tabs.last).to eq("Settings")
    expect(page.at_css(".blank")).to be_nil
    mail.update!(state: "ready")
    get tenant_path("old", tab: "settings")
    expect(banner).to eq([ "wait", "Waiting for you", "Continue deleting it", tenant_path("old", tab: "settings", anchor: "delete") ])
    expect(page.at_css(".ask b").text).to eq("Continue")
    expect(tabs.last).to eq("Settings1, 1 needs you")
    card = page.at_css("section#delete")
    expect(card.text).not_to include("Next:") # the list has its steps
    expect(card.css("ol li").first["aria-current"]).to eq("step")
    allow_any_instance_of(TenantDeletion).to receive(:refusal).and_return("Change #9 for the tenants file is still open: approve or reject it first.")
    get tenant_path("old")
    expect(banner.first(3)).to eq([ "warn", "Can't go on deleting it yet", "Change #9 for the tenants file is still open: approve or reject it first." ])
    allow_any_instance_of(TenantDeletion).to receive(:refusal).and_call_original
    mail.update!(state: "creating")
    vm("late", tenant: "old", network: "tenant") # his to deal with, before the other tenant
    get tenant_path("old")
    expect(banner.first(3)).to eq([ "warn", "Can't go on deleting it yet", "late is in tenant old, or on the way there: retire it first." ])
    old.update!(state: "creating", interface_identifier: nil, change_request: change(state: "rejected", merged: false, files: tenant_files("old")))
    get tenant_path("old")
    expect(banner[1]).to eq("Can't clear it yet")
    Instance.delete_all
    get tenant_path("old")
    expect(page.at_css(".blank").text.squish).to eq("No instances yet") # nothing has read a root it hasn't got
  end

  describe "the assignment's hand step" do
    let!(:first) { change(files: tenant_files("ci")) }
    let!(:ci) do
      tenant("ci", posture: "private", vlan: 2901, subnet: "10.29.192.0/28", state: "awaiting_assignment", change_request: first,
                   vlan_device: "vlan03", note: "OPNsense refused the assignment: no privilege.")
    end

    it "takes the identifier OPNsense gave it and checks it, or tries again, one run at a time" do
      get tenant_path("ci")
      form = page.at_css("#request_refused form#assign")
      expect(form["action"]).to eq(assign_tenant_path("ci"))
      field = form.at_css("input#assign_interface")
      expect(form.at_css("label[for=assign_interface]").text).to eq("Identifier OPNsense gave it")
      expect(field["pattern"]).to eq("opt[0-9]+")
      expect(field["aria-describedby"]).to eq("assign_interface_hint")
      expect(form.css("button[name=step]").map { [ _1["value"], _1.text ] }).to eq([ %w[verify I've\ assigned\ it], [ "assign", "Try again" ] ])

      post assign_tenant_path("ci"), params: { step: "verify", interface: "eth0" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#assign_interface_error").text).to include("Must be the identifier OPNsense gave the interface, such as opt9")
      expect(page.at_css("input#assign_interface")["autofocus"]).to eq("autofocus")
      expect(page.at_css("input#assign_interface")["aria-describedby"]).to eq("assign_interface_error assign_interface_hint")
      expect(page.at_css(".notice-alert a[href='#assign']")).to be_present
      expect(Run.count).to eq(0)

      post assign_tenant_path("ci"), params: { step: "verify", interface: " opt12 " }
      run = Run.sole
      expect(run.parameters).to eq("tenant" => "ci", "step" => "verify", "interface" => "opt12")
      expect(response).to redirect_to(run_path(run))
      expect(flash[:notice]).to eq("Checking t_ci in OPNsense.")

      post assign_tenant_path("ci"), params: { step: "assign" } # one at a time
      expect(response).to redirect_to(tenant_path("ci", anchor: "assign"))
      expect(flash[:alert]).to start_with("Tenant ci can't take that step now")

      run.update!(state: "failed", failure_reason: "refused")
      post assign_tenant_path("ci"), params: { step: "assign", interface: "opt99" }
      again = Run.order(:id).last
      expect(again.parameters).to eq("tenant" => "ci", "step" => "assign")
      expect(flash[:notice]).to eq("Assigning t_ci in OPNsense again.")

      post assign_tenant_path("ci"), params: { step: "sideways" }
      expect(response).to redirect_to(tenant_path("ci", anchor: "assign"))
      post assign_tenant_path("platform"), params: { step: "assign" } # legacy platform has no network
      expect(response).to redirect_to(tenants_path)
      expect(flash[:alert]).to eq("There is no new tenant platform: only a new tenant has a network to assign or delete.")
    end

    it "offers Try again beside a creating tenant whose last assignment failed" do
      ci.update!(state: "creating", note: nil)
      get tenant_path("ci")
      expect(page.at_css("form#assign")).to be_nil
      Run.create!(job_type: "tenant_assign", parameters: { "tenant" => "ci", "step" => "assign" }, root: "ci", state: "failed", failure_reason: "error", **Run.starter_columns(Audit::SYSTEM))
      get tenant_path("ci")
      form = page.at_css("#request_refused form#assign")
      expect(form.at_css("input#assign_interface")).to be_nil
      expect(form.css("button").map(&:text)).to eq([ "Try again" ])
    end
  end

  describe "a legacy tenant with the console" do
    let!(:console) { vm("console", tenant: "legacy/platform", protected: true) }

    before do
      vm("lb", tenant: "legacy/platform")
      Run.create!(job_type: "plan", parameters: { "root" => "legacy/platform" }, root: "legacy/platform", state: "running", **Run.starter_columns(Audit::SYSTEM))
    end

    it "offers only Move VMs out, says the console moves last, and reads every tab" do
      console_vm_in!
      get legacy_tenant_path("platform")
      expect(text).to include("Legacy", "Reading it again now.")
      expect(page.at_css("button[aria-disabled=true][aria-describedby=move_refused]").text).to eq("Move instances out")
      expect(page.at_css("#move_refused").text).to include("No new tenant can take its instances yet")
      expect(page.at_css("#legacy_why a")).to be_nil # no new tenant called platform
      expect(fourth).to eq([ "Legacy protected /24 Moves last, by hand, from Settings", "Legacy protected /24 Move out from Settings" ])

      get legacy_tenant_path("platform", tab: "access")
      expect(text).to include("No inbound rules", "No outbound rules")
      get legacy_tenant_path("platform", tab: "activity")
      expect(text).to include("No changes yet")
      expect(page.css("section[aria-labelledby=runs_heading] .tn").size).to eq(1)
    end

    it "refuses the request form by its address: a legacy tenant takes no new VMs" do
      get new_vm_request_path(tenant: "legacy/platform")
      follow_redirect!
      expect(page.at_css("#tenant_refused[role=alert]").text.squish).to include("platform (Legacy) Legacy is a legacy tenant: it takes no new instances")
    end

    it "lists a VM no plan has placed as not recorded" do
      console.update!(network: nil)
      get legacy_tenant_path("platform")
      expect(fourth.first).to eq("Not recorded Created before the console")
    end
  end

  it "says a legacy tenant with no VMs has none left, on each tab, and draws Move VMs out off" do
    get legacy_tenant_path("shadetree")
    expect(page.at_css(".blank strong").text).to eq("No instances left")
    expect(place).to eq("Legacy No instances left")
    expect(page.at_css("button[aria-disabled=true][aria-describedby=move_refused]").text).to eq("Move instances out")
    expect(page.at_css("#move_refused").text).to include("shadetree (Legacy) has no instances left to move.")
    expect(facts(legacy_tenant_path("shadetree", tab: "settings"))["Addresses"]).to eq("No instances left")
    expect(page.at_css("#legacy_delete_refused").text.squish).to eq("Can't delete now. Its root hasn't been read for this card yet: Check again runs a plan that reads its state.")
    expect(page.at_css("a[href='#{instances_path(tenant: 'legacy/shadetree')}']")).to be_nil
    # The Backups tab is gone (owner, 2026-12-17): its old address shows VMs, as an unknown tab does.
    %w[backups nope].each do |tab|
      get legacy_tenant_path("shadetree", tab:)
      expect(page.at_css("nav.tabs a[aria-current=page]").text.squish).to eq("Instances")
    end
    vm("ghost", tenant: "legacy/shadetree", network: nil)
    get legacy_tenant_path("shadetree")
    expect(place).to eq("Legacy Its network isn't recorded")
    expect(facts(legacy_tenant_path("shadetree", tab: "settings"))["Addresses"]).to eq("Not recorded")
  end

  it "has no page for an unknown or reserved name, nor for a legacy tenant's name without legacy/, and a short one for a deleted legacy tenant" do
    tenant("web")
    [ tenant_path("nope"), tenant_path("fleet"), legacy_tenant_path("web"), legacy_tenant_path("nope"), tenant_path("network"), tenant_path("host"), "/tenants/legacy",
      "/tenants/Fleet", "/tenants/legacy/fleet/x", "/tenants/%3Cscript%3E" ].each do |path|
      get path
      expect(response).to have_http_status(:not_found), path
    end
    Tenant.find_by!(key: "legacy/homealert").update!(deleted_at: Time.current)
    get legacy_tenant_path("homealert")
    expect(page.at_css("#deleted_heading").text).to eq("homealert (Legacy) is deleted") # LEGACY-TENANT-DELETE
    # Only the path picks the legacy tenant: ?legacy=1 on a new tenant's path is ignored.
    get tenant_path("homealert", legacy: "1")
    expect(response).to have_http_status(:not_found)
    tenant("homealert", vlan: 2702, subnet: "10.27.192.16/28")
    get tenant_path("homealert", legacy: "1")
    expect(page.at_css("h1").text.squish).to eq("homealert")
    expect(page.at_css("#legacy_tag")).to be_nil
  end

  describe "the old /projects paths (TENANT-RENAME)" do
    it "redirects each to its tenant's path for good, keeping the query string" do
      get "/projects"
      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to(tenants_path)
      get "/projects/fleet?tab=access"
      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to("#{legacy_tenant_path('fleet')}?tab=access")
      get "/projects/tenant/new"
      expect(response).to redirect_to(new_tenant_path)
      # An old tenant path goes to the tenant the rename mapped the project's to, else the legacy tenant.
      get "/projects/fleet/tenant"
      expect(response).to redirect_to(legacy_tenant_path("fleet"))
      tenant("fleet")
      get "/projects/fleet/tenant?tab=activity"
      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to("#{tenant_path('fleet')}?tab=activity")
      get "/projects/fleet/tenant/assign"
      expect(response).to redirect_to(tenant_path("fleet"))
      get "/projects/Bad%20Name"
      expect(response).to have_http_status(:not_found)
    end

    it "answers an old tenant form's POST with 410 Gone and a link, doing nothing" do
      tenant("fleet")
      [ "/projects/fleet/tenant/delete", "/projects/fleet/tenant/assign", "/projects/shadetree/tenant/unassigned" ].each do |path|
        post path, params: { step: "assign", confirm_name: "fleet" }
        expect(response).to have_http_status(:gone)
        expect(page.at_css("main").text.squish).to include("This form is from before tenants replaced projects, so nothing was done.")
      end
      expect(page.at_css("main a[href='#{legacy_tenant_path('shadetree')}']").text).to eq("Open the tenant's page")
      post "/projects/tenant", params: { posture: "protected" }
      expect(response).to have_http_status(:gone)
      expect(page.at_css("main a[href='#{new_tenant_path}']").text).to eq("Open Create tenant")
      expect(Tenant.networked.count).to eq(1)
      expect(Run.count).to eq(0)
      expect(ChangeRequest.count).to eq(0)
    end

    it "shows a list filtered to an old project as filtered to its legacy tenant" do
      get "/instances?project=fleet&q=web"
      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to("/instances?q=web&tenant=legacy%2Ffleet")
      get "/activity?project=fleet"
      expect(response).to redirect_to("/activity?tenant=legacy%2Ffleet")
    end
  end

  # Write its root (TENANT-CREATE, ADR 0023 point 7): a ready tenant without its root, mapped by TENANT-RENAME or made
  # before TENANT-CREATE, opens one change with the root's three files; refused with the reason otherwise.
  describe "Write its root" do
    let!(:web) { tenant("web", posture: "public", vlan: 2801, subnet: "10.28.192.0/28", change_request: change(files: tenant_files("web"))) }

    it "opens the change and goes to it, then the page links to it in place of the button" do
      post write_tenant_root_path("web")
      created = ChangeRequest.find_by!(kind: "tenant", target_path: "tf-config/tenants/web/backend.tf")
      expect(response).to redirect_to(change_request_path(created))
      expect(flash[:notice]).to eq("Preparing web for instances. It needs your approval once it is ready.")
      expect(created).to have_attributes(tenant_step: "root", roots: [ "web" ], title: "Write tenant web's root")
      expect(web.reload.root_change_request).to eq(created)
      expect(AuditEvent.find_by!(action: Audit::Actions::CHANGE_PROPOSED).changeset).to include("tenant" => "web", "root" => "tf-config/tenants/web")

      get tenant_path("web")
      expect(page.at_css("#root_pending").text.squish).to eq("Change ##{created.id} is writing it (proposing).")
      expect(page.at_css("#request_refused form")).to be_nil

      post write_tenant_root_path("web")
      expect(response).to redirect_to(tenant_path("web", anchor: "root_heading"))
      expect(flash[:alert]).to eq("Nothing was opened: change ##{created.id} is writing tenant web's root: approve it, or Plan again it, from its page.")
      expect(ChangeRequest.where(target_path: "tf-config/tenants/web/backend.tf").count).to eq(1)
    end

    it "says why it can't be written: the state bucket's prefixes, a tenant not ready, a root written, a legacy tenant" do
      state_bucket!(prefixes: "projects/", actor: operator)
      get tenant_path("web")
      expect(page.at_css("#root_refused").text.squish).to start_with("Can't write it now. The state bucket integration doesn't list tenants/ among its prefixes")
      post write_tenant_root_path("web")
      expect(flash[:alert]).to start_with("Nothing was opened: the state bucket integration doesn't list tenants/")
      expect(ChangeRequest.where(kind: "tenant", target_path: "tf-config/tenants/web/backend.tf")).to be_empty

      request = TenantRootRequest.new(tenant: web)
      expect(request.offered?).to be(true)
      web.update!(state: "awaiting_assignment")
      expect(request).to have_attributes(offered?: false, refusal: "Tenant web isn't ready (awaiting assignment): its root is written once it is.")
      web.update!(state: "ready", root_written: true)
      expect(request.refusal).to eq("Tenant web's root is written already.")
      legacy = TenantRootRequest.new(tenant: Tenant.find_by!(key: "legacy/fleet"))
      expect(legacy).to have_attributes(offered?: false, refusal: "Tenant fleet (Legacy) is a legacy tenant: its root is tf-config/projects/fleet, written by hand.")
      post write_tenant_root_path("nope")
      expect(response).to redirect_to(tenants_path)
    end

    it "says another change took the root's files when the database refuses a second one" do
      allow(ChangeRequest).to receive(:propose!).and_raise(ActiveRecord::RecordNotUnique)
      post write_tenant_root_path("web")
      expect(flash[:alert]).to eq("Nothing was opened: another change for tenant web's root was opened just now: open it from Activity.")
    end
  end

  # A new tenant's page once its root is written (mockups tenant.html, tenant-creating.html): its root and state prefix,
  # Request VM into it, and Delete taking its root folder too.
  describe "a new tenant with its own root (TENANT-CREATE)" do
    it "offers Request VM into its root once ready, and its Delete says the root folder goes" do
      made = change(files: tenant_files("ci"))
      ci = tenant("ci", change_request: made, root_written: true)
      expect(facts(tenant_path("ci", tab: "settings"))).to include("Root" => "tf-config/tenants/ci", "State" => "tenants/ci")
      expect(page.at_css("main a.btn[href='#{new_vm_request_path(tenant: 'ci')}']").text).to eq("Request instance")
      expect(page.at_css("#request_refused")).to be_nil
      delete = page.at_css("section#delete")
      expect(delete.text.squish).to include("its VLAN device and its port group, and its root folder tf-config/tenants/ci/.", "The empty state object stays in the bucket.")

      ci.update!(state: "deleting", interface_identifier: nil, unassigned_at: Time.current, root_resources: 2, root_checked_at: Time.utc(2026, 12, 14, 9, 30))
      get tenant_path("ci", tab: "settings")
      delete = page.at_css("section#delete")
      expect(delete.text.squish).to include("A change removes its VLAN device (network project), then its port group (host root), and deletes its root's files in tf-config/tenants/ci/, " \
                                            "under one approval. The worker first checks that the root's state holds no resource.")
      expect(delete.at_css("#root_state").text.squish).to eq("Its root's state held 2 resources when the worker last checked it (14 Dec 09:30 UTC): retire or move them out, then continue deleting it again.")
    end

    it "shows a creating tenant's root, written by change 1, and Request VM off until it's ready" do
      made = change(state: "applied", files: tenant_files("ci"))
      tenant("ci", state: "creating", change_request: made, root_written: true)
      expect(facts(tenant_path("ci", tab: "settings"))).to include("Root" => "tf-config/tenants/ci", "State" => "tenants/ci")
      expect(page.at_css("button[aria-disabled=true][aria-describedby=request_refused]").text).to eq("Request instance")
      expect(page.at_css("#request_refused").text.squish).to include("Request instance opens when tenant ci is ready", "Its port group, VLAN device and empty root tf-config/tenants/ci are applied.")
    end
  end

  describe "Create tenant" do
    it "takes a name and a posture, and shows what each posture creates, its root included, and how it's made" do
      get new_tenant_path
      expect(response.headers["Cache-Control"]).to include("no-store")
      field = page.at_css("input#tenant_request_name")
      expect(field.attributes.slice("maxlength", "pattern", "required").transform_values(&:value)).to eq("maxlength" => "24", "pattern" => "[a-z][a-z0-9\\-]{0,23}", "required" => "required")
      expect(field["aria-describedby"]).to eq("tenant_request_name_hint")
      expect(page.at_css("#tenant_request_name_hint").text).to include("Not legacy, network, host or new, and not starting legacy-.")
      # The legacy-namesake notes sit in a polite live region, so one shown as the name is typed is announced.
      expect(page.at_css("[data-posture-preview-target=legacy]").parent["aria-live"]).to eq("polite")
      expect(page.at_css("select")).to be_nil # never a project or legacy tenant to convert
      expect(page.css("input[name='tenant_request[posture]']").pluck("value")).to eq(%w[public protected private])
      expect(page.at_css("input[name='tenant_request[posture]'][checked]")["value"]).to eq("protected")
      previews = page.css("[data-posture-preview-target=preview]")
      expect(previews.map { [ _1["data-posture"], _1["hidden"].nil? ] }).to eq([ [ "public", false ], [ "protected", true ], [ "private", false ] ]) # the chosen one shown
      expect(previews[1].text.squish).to include("2701, the next free in 2701–2799", "10.27.192.0/28: gateway 10.27.192.1, 13 instance addresses 10.27.192.2–10.27.192.14",
                                                 "Port group t_<name> on vSwitch0", "VLAN device on igb1", "alias opw_t_<name>",
                                                 "tf-config/tenants/<name>/, state prefix tenants/<name>: backend.tf, providers.tf, variables.tf and the provider lock, generated by the console, with no instances yet")
      expect(previews[1].css("[data-posture-preview-target=root]").map(&:text)).to eq([ "<name>", "<name>" ])
      expect(previews[0].text.squish).to include("2801", "Public's uplink is a direct cable")
      expect(page.css("section[aria-labelledby=creates_heading] ol li").map { _1.text.squish.first(30) })
        .to eq([ "Change 1, one approval: the ne", "The worker assigns the interfa", "Change 2: Kea DHCP, the alias," ])
      # A note per legacy tenant, shown when its name is typed (posture_preview_controller.js).
      notes = page.css("[data-posture-preview-target=legacy]")
      expect(notes.map { [ _1["data-name"], _1["hidden"].nil? ] }).to eq([ [ "fleet", false ], [ "homealert", false ], [ "platform", false ], [ "shadetree", false ] ]) # all hidden
      expect(page.at_css("button[type=submit]")["disabled"]).to be_nil
      expect(page.at_css("main a[href='#{tenants_path}']")).to be_present
    end

    it "opens change 1 and goes to it, and says why it can't" do
      post tenants_path, params: { tenant_request: { name: "web", posture: "private" } }
      created = ChangeRequest.find_by!(kind: "tenant")
      expect(response).to redirect_to(change_request_path(created))
      expect(flash[:notice]).to eq("Creating tenant web. It needs your approval once it is ready.")
      expect(Tenant.find_by!(key: "web")).to have_attributes(posture: "private", vlan_id: 2901, state: "creating", root: "tf-config/tenants/web")
      expect(created).to have_attributes(roots: %w[web host network], paths: include("tf-config/tenants/web/providers.tf"))

      get new_tenant_path
      expect(page.at_css(".notice-alert").text.squish).to eq("Can't create a tenant now. Tenant web is still being created: create one tenant at a time.")
      button = page.at_css("button[aria-disabled=true]")
      expect(button.text).to eq("Open change")
      expect(button["type"]).to eq("button")
      expect(button["aria-describedby"]).to eq("tenant_request_refused")
      get tenants_path
      expect(page.at_css("main a.btn")).to be_nil
      expect(page.at_css("#create_tenant_refused").text).to eq("Finish creating web first")

      Tenant.networked.update_all(state: "ready")
      ChangeRequest.update_all(state: "applied")
      post tenants_path, params: { tenant_request: { name: "web", posture: "public" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css(".notice-alert")).to be_nil # the name's refusal is under its field
      expect(page.at_css("#tenant_request_name_error").text).to eq("web is a tenant already (ready). A new name can match a legacy tenant's, never another new tenant's.")
      field = page.at_css("input#tenant_request_name")
      expect(field.attributes.slice("aria-invalid", "aria-describedby", "value").transform_values(&:value))
        .to eq("aria-invalid" => "true", "aria-describedby" => "tenant_request_name_error tenant_request_name_hint", "value" => "web")
      post tenants_path, params: { tenant_request: { name: "network", posture: "public" } }
      expect(page.at_css("#tenant_request_name_error").text).to eq("network is reserved: it's the root that holds the console's OPNsense rules. legacy, host and new are reserved too.")
      post tenants_path, params: { tenant_request: { name: "Fleet DB", posture: "public" } }
      expect(page.at_css("#tenant_request_name_error").text).to eq("Use lower-case letters, digits and hyphens, starting with a letter, 24 at most: for example fleet-db.")
      post tenants_path, params: { tenant_request: { name: "ci", posture: "sideways" } }
      expect(page.at_css("#tenant_request_posture_error").text).to eq("Choose a posture: public, protected, or private.")
      expect(page.at_css("fieldset")["aria-describedby"]).to eq("tenant_request_posture_error")
      post tenants_path, params: { tenant_request: "nope" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(Tenant.networked.count).to eq(1)
    end

    it "takes a legacy tenant's name, saying so, and creates the new tenant beside it" do
      post tenants_path, params: { tenant_request: { name: "homealert", posture: "protected" } }
      change = ChangeRequest.find_by!(kind: "tenant")
      expect(response).to redirect_to(change_request_path(change))
      expect(Tenant.where(name: "homealert").order(:legacy).pluck(:key)).to eq(%w[homealert legacy/homealert])

      # The form sent back with the name (another refusal): the note shows for it, and the field points to it.
      post tenants_path, params: { tenant_request: { name: "homealert", posture: "protected" } }
      note = page.at_css("#legacy_namesake_homealert")
      expect(note["hidden"]).to be_nil
      expect(note.text.squish).to include("A legacy tenant is also called homealert. That's allowed: they're separate tenants with separate roots.",
                                          "the legacy one carries a Legacy tag", "Its root stays in tf-config/projects/homealert, and only the new one gets a VLAN.")
      expect(page.at_css("#legacy_namesake_fleet")["hidden"]).not_to be_nil
      expect(page.at_css("input#tenant_request_name")["aria-describedby"]).to eq("tenant_request_name_hint legacy_namesake_homealert")
      expect(page.at_css("[data-posture=protected]").text.squish).to include("tf-config/tenants/homealert/", "Port group t_homealert")
    end

    it "refuses a posture run out under the lock, an open tenants-file change, the state bucket's prefixes, and a create that another beat to the file" do
      allow(Tenant).to receive(:allocate!).and_raise(ArgumentError, "every private VLAN ID (2901-2999) is taken")
      post tenants_path, params: { tenant_request: { name: "web", posture: "private" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css(".notice-alert").text).to include("Every private VLAN ID (2901-2999) is taken.")
      allow(Tenant).to receive(:allocate!).and_call_original

      open = change(kind: "tenant", state: "waiting_for_approval", merged: false, files: tenant_files("ci", "drop"), target_path: Generated::TenantsFile::PATH)
      post tenants_path, params: { tenant_request: { name: "web", posture: "private" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css(".notice-alert").text).to include("Change ##{open.id} for the tenants file is still open.")
      open.update!(state: "rejected")

      state_bucket!(prefixes: "projects/", actor: operator)
      get new_tenant_path
      expect(page.at_css("#tenant_request_refused").text.squish).to start_with("Can't create a tenant now. The state bucket integration doesn't list tenants/ among its prefixes")
      get tenants_path
      expect(page.at_css("#create_tenant_refused").text).to eq("Set up the state bucket first")
      state_bucket!(actor: operator)

      allow(ChangeRequest).to receive(:propose!).and_raise(ActiveRecord::RecordNotUnique)
      post tenants_path, params: { tenant_request: { name: "web", posture: "private" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css(".notice-alert").text).to include("Another tenant change was opened just now")
      expect(Tenant.networked.count).to eq(0) # the VLAN and /28 it held went back with the transaction
    end

    it "says a posture is full on its radio, starting at the first with room, and refuses it under the postures" do
      allow(Tenant).to receive(:next_free).and_call_original
      allow(Tenant).to receive(:next_free).with("public").and_return(nil)
      allow(Tenant).to receive(:next_free).with("protected").and_return(nil)
      get new_tenant_path
      expect(page.at_css("[data-posture=public]").text.squish).to include("Public is full")
      expect(page.css("input[name='tenant_request[posture]'][disabled]").pluck("value")).to eq(%w[public protected])
      expect(page.at_css("input[name='tenant_request[posture]'][checked]")["value"]).to eq("private")
      full = "Public is full: every /28 in 10.28.192.0/20 is taken. Delete a public tenant first, or choose protected or private."
      expect(page.css("label.pick small").map(&:text).first).to eq(full)
      post tenants_path, params: { tenant_request: { name: "web", posture: "public" } }
      expect(page.at_css("#tenant_request_posture_error").text).to eq(full)
      expect(ChangeRequest.count).to eq(0)
    end
  end
end
