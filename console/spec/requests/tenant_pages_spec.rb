require "rails_helper"

# Tenants and a tenant's page (PROJECT-PAGES, TENANT-RENAME, FR-6.7, FR-S.7, FR-1.2; mockups tenants.html, tenant.html,
# tenant-legacy.html, tenant-access/activity/backups.html): the list with new and legacy tenants, each tab of a new and a
# legacy tenant, a new tenant and a legacy tenant of one name, the old /projects paths, and Create tenant by name.
RSpec.describe "Tenants", :signed_in, type: :request do
  # Create tenant and Write its root need the state bucket's tenants/ prefix (TENANT-CREATE).
  before { state_bucket!(actor: operator) }

  def page = Nokogiri::HTML(response.body)

  def text = page.text.squish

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

  def facts = page.css(".tenant-facts > div").to_h { [ _1.at_css("dt").text, _1.at_css("dd").text.squish ] }

  def rail = page.css("ul[aria-label='Tenant health'] a.signal").map { _1.xpath("./span").map { |s| s.text.squish } }

  describe "the list" do
    it "lists new tenants, then legacy ones tagged Legacy, the VMs to move, and the room left" do
      tenant("fleet", change_request: change(files: tenant_files("fleet")))
      creating = change(state: "waiting_for_approval", files: tenant_files("ci"), merged: false)
      tenant("ci", posture: "private", vlan: 2901, subnet: "10.29.192.0/28", state: "creating", change_request: creating)
      vm("fleet", network: "tenant")
      vm("sandbox")
      security = vm("security", tenant: "legacy/homealert", network: "public")
      vm("console", tenant: "legacy/platform", protected: true)
      vm("lb", tenant: "legacy/platform")

      get tenants_path
      expect(page.at_css("h1").text).to eq("Tenants")
      expect(page.at_css("title").text).to eq("Tenants · Homelab Cloud")
      expect(page.at_css("main a.btn[href='#{new_tenant_path}']")).to be_nil # ci is being created: one at a time
      expect(page.at_css("#create_tenant_refused").text).to include("Tenant ci is still being created")
      expect(page.at_css("#tenants_heading").text).to eq("6 tenants, 2 of them new")
      rows = page.css("section[aria-labelledby=tenants_heading] tbody tr").map { _1.css("td").map { |td| td.text.squish } }
      expect(rows).to eq([ [ "ci", "Private", "2901", "10.29.192.0/28", "0 of 13", "Waiting for you, change ##{creating.id}" ],
                           [ "fleet", "Protected", "2701", "10.27.192.0/28", "1 of 13", "Ready, root not written yet" ], # legacy fleet's VM on its network counts
                           [ "fleet (Legacy) Legacy", "On the legacy protected /24 · 2 VMs left", "Move VMs out" ],
                           [ "homealert (Legacy) Legacy", "On the legacy public /24 · 1 VM left", "Move VMs out" ],
                           [ "platform (Legacy) Legacy", "On the legacy protected /24 · 2 VMs left; the console moves by hand", "Move VMs out" ],
                           [ "shadetree (Legacy) Legacy", "Legacy · no VMs left", "Empty" ] ])
      expect(page.at_css("a[href='#{instance_path(security, tab: 'settings', anchor: 'move_heading')}']").text).to eq("Move VMs out") # its first VM to move
      expect(page.at_css("tbody a[href='#{tenant_path('fleet')}']").text).to eq("fleet")
      legacy = page.at_css("tbody a.font-medium[href='#{legacy_tenant_path('fleet')}']")
      expect(legacy.text).to eq("fleet (Legacy)")
      expect(legacy.at_css(".sr-only").text).to eq(" (Legacy)")
      expect(legacy.next_element.attributes.slice("class", "aria-hidden").transform_values(&:value)).to eq("class" => "pill off", "aria-hidden" => "true")

      moves = page.css("section[aria-labelledby=move_heading] tbody tr").map { _1.css("td").map { |td| td.text.squish } }
      expect(moves).to eq([ [ "Public", "10.28.0.0/24", "homealert (Legacy) Legacy: security", "Move from each VM's Settings" ],
                            [ "Protected", "10.27.0.0/24", "fleet (Legacy) Legacy: sandbox platform (Legacy) Legacy: console, lb And image builds, until an images tenant exists",
                              "Move from each VM's Settings; the console by hand, last" ],
                            [ "Private", "10.29.0.0/24", "None", "Empty: retire it in OPNsense when you're ready" ] ])
      expect(page.css("section[aria-labelledby=room_heading] dd").map { _1.text.squish }).to eq([ "99 of 99 VLANs free (2801–2899), 10.28.192.0/20",
                                                                                                    "98 of 99 VLANs free (2701–2799), 10.27.192.0/20",
                                                                                                    "98 of 99 VLANs free (2901–2999), 10.29.192.0/20" ])
    end

    it "offers Create tenant while one can be made" do
      get tenants_path
      expect(page.at_css("main a.btn[href='#{new_tenant_path}']").text).to eq("Create tenant")
      expect(page.at_css("#create_tenant_refused")).to be_nil
    end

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
      paths = [ tenants_path, legacy_tenant_path("fleet"), legacy_tenant_path("fleet", tab: "access"), legacy_tenant_path("fleet", tab: "backups") ]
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
      expect(text).to include("Ready Protected")
      expect(facts).to eq("Network" => "VLAN 2701, 10.27.192.0/28, gateway 10.27.192.1", "Terraform root" => "tf-config/tenants/fleet (not written yet)",
                          "State" => "tenants/fleet", "Since" => "Change ##{made.id}, #{made.merged_at.utc.strftime('%-d %b')}", "OPNsense interface" => "t_fleet, opt9")
      expect(page.at_css(".callout-note").text.squish).to eq("Not the same as fleet (Legacy) Legacy. That's the former project fleet, with its own root in tf-config/projects/fleet.")
      expect(page.at_css(".callout-note a")["href"]).to eq(legacy_tenant_path("fleet"))
      # Its root isn't written yet (a tenant TENANT-RENAME mapped): no VM can be requested into it.
      expect(page.at_css("button[aria-disabled=true][aria-describedby=request_refused]").text).to eq("Request VM")
      expect(page.at_css("#request_refused").text.squish).to include("Its VM root isn't written yet", "no VM can be requested into it, or moved into it",
                                                                     "backend.tf, providers.tf, variables.tf and its provider lock, with state under tenants/fleet", "Its plan must show no changes")
      expect(page.at_css("#request_refused form")["action"]).to eq(write_tenant_root_path("fleet"))
      expect(page.at_css("#request_refused form button").text).to eq("Write its root")
      # Legacy fleet's VM on its network: listed apart, counted, and holding up its deletion.
      expect(text).to include("No VMs in fleet's own root yet: none in tf-config/tenants/fleet as its last plan read it.")
      expect(page.at_css("#namesake_vms").text.squish)
        .to eq("On its network: fleet, in the root of fleet (Legacy) Legacy. It counts toward this tenant's 13 addresses, and it moves into its own root with a move from its Settings tab.")
      expect(page.css("#namesake_vms a").map { _1["href"] }).to eq([ instance_path(fleet), legacy_tenant_path("fleet") ])
      expect(page.at_css("ul[aria-label='Tenant health']")).to be_nil
      expect(page.at_css("section#delete h2").text).to eq("Delete tenant fleet")

      get legacy_tenant_path("fleet")
      expect(response).to have_http_status(:ok)
      expect(page.at_css("h1").text).to eq("fleet")
      expect(page.at_css("title").text).to eq("fleet (Legacy) · Homelab Cloud")
      expect(page.at_css("main #legacy_tag.pill.off").text).to eq("Legacy")
      expect(page.css(".dot-status").map(&:text)).not_to include("Legacy") # the tag is its state
      expect(facts).to eq("Network" => "Legacy protected /24, 10.27.0.0/24", "Terraform root" => "tf-config/projects/fleet", "State" => "projects/fleet", "VMs" => "2 left")
      # No VM can move yet: tenant fleet's root isn't written, and TENANT-MOVE isn't built.
      expect(page.css("main a.btn")).to be_empty
      expect(page.at_css("button[aria-disabled=true][aria-describedby=move_refused]").text).to eq("Move VMs out")
      expect(page.at_css("#move_refused").text.squish).to eq("Move VMs out isn't open yet. Tenant fleet's VM root isn't written yet (TENANT-CREATE), so no VM moves into it; " \
                                                             "moving into another new tenant arrives with TENANT-MOVE.")
      expect(page.at_css("a[href^='#{new_vm_request_path}']")).to be_nil
      expect(page.at_css("a[href^='#{new_tenant_path}']")).to be_nil
      why = page.at_css("#legacy_why")
      expect(why.at_css("h2").text).to eq("A legacy tenant takes no new VMs")
      expect(why.text.squish).to include("fleet is the former project fleet", "never gets a VLAN", "Request new VMs in a new tenant, such as fleet.")
      expect(why.at_css("a")["href"]).to eq(tenant_path("fleet"))
      expect(page.css("td.c-name a").map(&:text)).to eq(%w[fleet sandbox])
      expect(page.css("td.c-net").map { _1.text.squish }).to eq([ "Tenant fleet In its /28", "Legacy protected /24 Move out from Settings" ])
      expect(page.at_css("td.c-net a")["href"]).to eq(instance_path(sandbox, tab: "settings", anchor: "move_heading"))
      expect(text).to include("sandbox is still on the legacy protected /24", "it gets a new address in that tenant's /28")
      expect(page.at_css("a[href='#{instances_path(tenant: 'legacy/fleet')}']").text).to eq("Open in Instances")
      delete = page.at_css("section#delete")
      expect(delete.at_css("h2").text).to eq("Delete legacy tenant fleet")
      expect(delete.at_css("button.btn-danger[aria-disabled=true]").text).to eq("Delete fleet (Legacy)")
      expect(delete.at_css("#legacy_delete_refused").text.squish).to eq("Can't delete now. fleet (Legacy) still has fleet and sandbox: move or retire them first. Deleting a legacy tenant arrives with LEGACY-TENANT-DELETE.")
      expect(page.at_css("form[action^='/tenants/fleet']")).to be_nil # no network to assign or delete
    end

    it "opens Move VMs out on the legacy page once the new tenant of its name can take a VM, and says why not otherwise" do
      fleet_tenant.update!(root_written: true)
      get legacy_tenant_path("fleet")
      expect(page.css("main a.btn").map { [ _1.text, _1["href"] ] }).to eq([ [ "Move VMs out", instance_path(sandbox, tab: "settings", anchor: "move_heading") ] ])
      expect(page.at_css("#move_refused")).to be_nil
      fleet_tenant.update!(state: "deleting")
      get legacy_tenant_path("fleet")
      expect(page.at_css("#move_refused").text).to include("No new tenant can take its VMs yet: create one on Tenants, and move them once it's ready with its root written.")
      Instance.where(tenant: "legacy/fleet").update_all(removed_at: Time.current)
      get legacy_tenant_path("fleet")
      expect(page.at_css("#move_refused").text).to include("fleet (Legacy) has no VMs left to move.")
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
      expect(page.at_css("nav.tab-bar a[aria-current=page]").text.squish).to eq("Access")
      inbound = page.css("section[aria-labelledby=access_in_heading] tbody tr").map { _1.css("td").map { |td| td.text.squish } }
      expect(inbound).to eq([ [ "fleet 443/tcp", "https", "Nobody yet", "fleet's Access" ],
                              [ "sandbox 5432/tcp", "postgres", "Legacy protected /24 Tenant shadetree lb, on the legacy protected /24 The internet, WAN port 15432", "sandbox's Access" ] ])
      expect(page.at_css("section[aria-labelledby=access_in_heading] a[href='#{tenant_path('shadetree')}']").text).to eq("shadetree")
      outbound = page.css("section[aria-labelledby=access_out_heading] tbody tr").map { _1.css("td").first(2).map { |td| td.text.squish } }
      expect(outbound.first).to eq([ "web (shadetree (Legacy) Legacy), http From sandbox (legacy /24)", "80/tcp" ]) # a grant from tenant fleet names the new tenant, not this one
      expect(outbound.size).to eq(3)
      expect(text).to include("fleet (Legacy) Legacy is a legacy tenant: its VMs share their legacy /24s with other tenants' VMs", "fleet is on tenant fleet's network.")

      get tenant_path("fleet", tab: "access")
      outbound = page.css("section[aria-labelledby=access_out_heading] tbody tr").map { _1.css("td").first(2).map { |td| td.text.squish } }
      expect(outbound).to eq([ [ "web (shadetree (Legacy) Legacy), http From tenant fleet", "80/tcp" ] ])
      expect(text).to include("fleet's VMs reach each other freely; no grant is needed.")
    end

    it "shows the legacy tenant's Activity tab: its newest changes and runs, and how many need you" do
      run = Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", **Run.starter_columns(Audit::SYSTEM))
      waiting = change(root: "legacy/fleet", kind: "resize", state: "waiting_for_approval", merged: false, target_path: "tf-config/projects/fleet/instance_fleet.tf")
      failed = change(root: "legacy/fleet", kind: "resize", state: "failed", target_path: "tf-config/projects/fleet/instance_sandbox.tf")
      grant = access("sandbox", network: "protected", tenant: nil)
      change(root: "legacy/shadetree", kind: "resize", state: "applied", target_path: "tf-config/projects/shadetree/instance_web.tf")
      get legacy_tenant_path("fleet", tab: "activity")
      expect(page.at_css("nav.tab-bar a[aria-current=page]").text.squish).to eq("Activity2 (2 need you)")
      changes = page.css("section[aria-labelledby=changes_heading] .feed-row a").map(&:text)
      expect(changes).to eq([ grant, failed, waiting ].map { "Change ##{_1.id}" })
      expect(text).to include("Failed, merged: plan again", "Waiting for approval")
      expect(page.css("section[aria-labelledby=runs_heading] .feed-row a").map(&:text)).to eq([ "Plan ##{run.id} · fleet (Legacy)" ])
      expect(page.css("a[href='/activity?tenant=legacy%2Ffleet']").map(&:text)).to eq([ "All of fleet's runs" ])

      get tenant_path("fleet", tab: "activity") # the new tenant's own: its tenant change
      expect(page.css("section[aria-labelledby=changes_heading] .feed-row a").map(&:text)).to eq([ "Change ##{made.id}" ])
    end

    it "shows the legacy tenant's Backups tab: each VM's policy, latest check and restore test" do
      InstanceService.create!(tenant: "legacy/fleet", name: "sandbox", state: "generated", commit_sha: "a" * 40, synced_at: Time.current,
                              services: { "backup_agent" => { "method" => "pg_dump", "interval" => "daily", "at" => "03:00", "databases" => [ "fleet_production" ] } })
      BackupCheck.create!(tenant: "legacy/fleet", name: "sandbox", kind: "status", state: "ok", summary: "Last dump today, 412 MB.", checked_at: 2.hours.ago)
      BackupCheck.create!(tenant: "legacy/fleet", name: "sandbox", kind: "restore_test", state: "ok", summary: "Passed: 18 tables.", checked_at: 1.day.ago)
      get legacy_tenant_path("fleet", tab: "backups")
      rows = page.css("section[aria-labelledby=backups_heading] tbody tr").map { _1.css("td").map { |td| td.text.squish } }
      expect(rows[0]).to eq([ "fleet", "No policy", "Not backed up", "None", "Add a policy" ])
      expect(rows[1][0..1]).to eq([ "sandbox", "pg_dump daily at 03:00 UTC fleet_production" ])
      expect(rows[1][2]).to start_with("Last dump today, 412 MB. Checked")
      expect(rows[1][3]).to start_with("Passed: 18 tables.")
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

    it "shows the header, the rail and the VMs tab, with Request VM fixed to the tenant" do
      get tenant_path("web")
      expect(facts["Terraform root"]).to eq("tf-config/tenants/web")
      expect(page.at_css("a.btn[href='#{new_vm_request_path(tenant: 'web')}']").text).to eq("Request VM")
      expect(page.at_css("#request_refused")).to be_nil
      expect(page.at_css(".callout-note")).to be_nil # no legacy namesake
      expect(rail).to eq([ [ "VMs", "2 of 13", "All in the tenant" ],
                           [ "Needs attention", "1 instance (needs attention)", "db: services check failed" ],
                           [ "Changes", "None waiting", "Nothing needs you" ],
                           [ "Access", "0 grants in, 0 out", "Enforced by OPNsense" ],
                           [ "Backups", "Up to date", "1 of 2 VMs has a policy" ] ])
      expect(page.css("ul[aria-label='Tenant health'] a").pluck("href")).to eq(%w[vms vms activity access backups].map { tenant_path("web", tab: _1) })
      expect(page.css("nav.tab-bar a").map { _1.text.squish }).to eq([ "VMs1 (1 needs attention)", "Access", "Activity", "Backups" ])
      expect(page.css("td.c-name a").map(&:text)).to eq(%w[db api]) # attention first
      expect(page.css("td.c-net").map { _1.text.squish }).to eq([ "Tenant web In its /28", "Tenant web In its /28" ])
    end

    it "reads each Backups and attention level on the rail" do
      BackupCheck.create!(tenant: "web", name: "db", kind: "status", state: "waiting", summary: "No backup yet.", checked_at: 1.minute.ago)
      ServiceCheck.delete_all
      get tenant_path("web")
      expect(rail[1]).to eq([ "Needs attention", "1 instance (needs attention)", "db: backups waiting" ])
      expect(rail[4]).to eq([ "Backups", "Waiting (needs attention)", "1 of 2 VMs has a policy" ])
      BackupCheck.create!(tenant: "web", name: "db", kind: "status", state: "problem", summary: "Overdue.", checked_at: Time.current)
      get tenant_path("web")
      expect(rail[4]).to eq([ "Backups", "Problem (needs attention)", "1 of 2 VMs has a policy" ])
      BackupCheck.delete_all
      get tenant_path("web")
      expect(rail[1]).to eq([ "Needs attention", "None", "Every instance is fine" ])
      expect(rail[4]).to eq([ "Backups", "Not checked yet", "1 of 2 VMs has a policy" ])
      InstanceService.delete_all
      db.update!(power_state: "off")
      get tenant_path("web")
      expect(rail[1]).to eq([ "Needs attention", "1 instance (needs attention)", "db: stopped" ])
      expect(rail[4]).to eq([ "Backups", "No policies", "0 of 2 VMs have a policy" ])
    end

    it "counts the changes that need you on the rail, and refuses Request VM on a full tenant" do
      waiting = change(root: "web", kind: "resize", state: "waiting_for_approval", merged: false, target_path: "tf-config/tenants/web/instance_api.tf")
      failed = change(root: "web", kind: "resize", state: "failed", target_path: "tf-config/tenants/web/instance_db.tf")
      allow_any_instance_of(Tenant).to receive(:vm_count).and_return(Tenants::VM_ADDRESSES)
      get tenant_path("web")
      expect(rail[2]).to eq([ "Changes", "2 need you (needs attention)", "##{waiting.id} waiting; ##{failed.id} apply failed" ])
      expect(page.at_css("button[aria-disabled=true][aria-describedby=request_refused]").text).to eq("Request VM")
      expect(page.at_css("#request_refused").text.squish).to include("Tenant web is full", "room for 13 VMs")
      expect(rail[0]).to eq([ "VMs", "13 of 13 (needs attention)", "All in the tenant" ])
    end
  end

  describe "a creating tenant" do
    let!(:first) { change(state: "waiting_for_approval", files: tenant_files("ci"), merged: false) }
    let!(:ci) { tenant("ci", posture: "private", vlan: 2901, subnet: "10.29.192.0/28", state: "creating", change_request: first) }

    it "refuses Request VM with why and the change, and leaves the rail out" do
      get tenant_path("ci")
      expect(text).to include("Waiting for you Private")
      expect(facts).to include("Change" => "Change ##{first.id}, opened #{first.created_at.utc.strftime('%-d %b %H:%M UTC')}", "OPNsense interface" => "Not assigned")
      expect(page.at_css("a[href^='#{new_vm_request_path}']")).to be_nil
      expect(page.at_css("button[aria-disabled=true]").text).to eq("Request VM")
      callout = page.at_css("#request_refused").text.squish
      expect(callout).to include("Request VM opens when tenant ci is ready", "Its first change, for its port group and VLAN device, is change ##{first.id} (waiting for approval).")
      expect(page.at_css("ul[aria-label='Tenant health']")).to be_nil
      expect(text).to include("Once the tenant is ready and its root written, a VM requested here takes the next free address in 10.29.192.0/28.")
      expect(page.at_css("section#delete h2").text).to eq("Clear tenant ci")

      first.update!(state: "applied", merge_sha: "e" * 40, merged_at: Time.current)
      get tenant_path("ci")
      expect(text).to include("Creating Private")
      expect(page.at_css("#request_refused").text.squish).to include("The worker is assigning the OPNsense interface", "change ##{first.id} (applied)")

      second = change(state: "proposing", files: tenant_files("ci", "assign"), merged: false)
      ci.update!(assign_change_request: second, interface_identifier: "opt12")
      get tenant_path("ci")
      expect(page.at_css("#request_refused").text.squish).to include("Its second change, for DHCP, the alias and the rules, is change ##{second.id} (proposing).")
    end

    it "says the assignment waits for the owner, and a deletion under way" do
      ci.update!(state: "awaiting_assignment", vlan_device: "vlan03", note: "OPNsense refused: no privilege.")
      get tenant_path("ci")
      expect(text).to include("Waiting for you")
      expect(page.at_css("#request_refused").text.squish).to include("assign the VLAN device vlan03 with description t_ci and address 10.29.192.1/28",
                                                                    "OPNsense refused: no privilege.")
      first.update!(state: "applied")
      ci.update!(state: "deleting", note: nil)
      get tenant_path("ci")
      expect(text).to include("Deleting Private")
      expect(page.at_css("#request_refused").text.squish).to include("Tenant ci is being deleted")
      expect(page.at_css("#request_refused a[href='#{tenant_path('ci', anchor: 'delete')}']")).to be_present
      dropping = change(state: "proposing", files: tenant_files("ci", "drop"), merged: false)
      ci.update!(delete_change_request: dropping)
      get tenant_path("ci")
      expect(page.at_css("#request_refused a[href='#{change_request_path(dropping)}']").text).to eq("change ##{dropping.id}")
    end

    it "refuses the request form by its address, with the reason before the form" do
      get new_vm_request_path(tenant: "ci")
      alert = page.at_css(".notice-alert[role=alert]")
      expect(alert.text.squish).to include("ci can't take a VM now.", "isn't ready yet (creating)")
      expect(alert.at_css("a")["href"]).to eq(tenant_path("ci"))
      expect(page.at_css("select#vm_request_tenant")).to be_present
    end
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
      expect(page.at_css("input#assign_interface")["aria-describedby"]).to eq("assign_interface_hint assign_interface_error")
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
      get legacy_tenant_path("platform")
      expect(text).to include("Legacy", "Planning now.")
      expect(page.at_css("button[aria-disabled=true][aria-describedby=move_refused]").text).to eq("Move VMs out")
      expect(page.at_css("#move_refused").text).to include("No new tenant can take its VMs yet")
      expect(page.at_css("#legacy_why a")).to be_nil # no new tenant called platform
      expect(page.at_css("ul[aria-label='Tenant health']")).to be_nil
      expect(page.css("td.c-net").map { _1.text.squish }).to eq([ "Legacy protected /24 Moves last, by hand, from Settings", "Legacy protected /24 Move out from Settings" ])

      get legacy_tenant_path("platform", tab: "access")
      expect(text).to include("platform (Legacy) Legacy is a legacy tenant: its VMs share their legacy /24s", "None of platform's VMs exposes a port on main",
                              "No other tenant's VM grants platform access. platform may reach no OPNsense alias outbound.")
      get legacy_tenant_path("platform", tab: "activity")
      expect(text).to include("No changes yet.")
      expect(page.css("section[aria-labelledby=runs_heading] .feed-row").size).to eq(1)
      get legacy_tenant_path("platform", tab: "backups")
      expect(page.css("section[aria-labelledby=backups_heading] tbody tr").size).to eq(2)
    end

    it "refuses the request form by its address: a legacy tenant takes no new VMs" do
      get new_vm_request_path(tenant: "legacy/platform")
      expect(page.at_css(".notice-alert[role=alert]").text.squish).to include("platform (Legacy) Legacy can't take a VM now.", "is a legacy tenant: it takes no new VMs")
    end

    it "lists a VM no plan has placed as not recorded" do
      console.update!(network: nil)
      get legacy_tenant_path("platform")
      expect(page.css("td.c-net").first.text.squish).to eq("Not recorded Created before the console")
    end
  end

  it "says a legacy tenant with no VMs has none left, on each tab, and draws Move VMs out off" do
    get legacy_tenant_path("shadetree")
    expect(text).to include("No VMs in shadetree (Legacy) yet")
    expect(facts).to include("Network" => "No VMs left", "VMs" => "None left")
    expect(page.at_css("button[aria-disabled=true][aria-describedby=move_refused]").text).to eq("Move VMs out")
    expect(page.at_css("#move_refused").text).to include("shadetree (Legacy) has no VMs left to move.")
    expect(page.at_css("#legacy_delete_refused").text.squish).to eq("Can't delete now. Deleting a legacy tenant arrives with LEGACY-TENANT-DELETE.")
    expect(page.at_css("a[href='#{instances_path(tenant: 'legacy/shadetree')}']")).to be_nil
    get legacy_tenant_path("shadetree", tab: "backups")
    expect(text).to include("No VMs in shadetree yet.")
    get legacy_tenant_path("shadetree", tab: "nope")
    expect(page.at_css("nav.tab-bar a[aria-current=page]").text.squish).to eq("VMs")
    vm("ghost", tenant: "legacy/shadetree", network: nil)
    get legacy_tenant_path("shadetree")
    expect(facts["Network"]).to eq("Not recorded")
  end

  it "has no page for an unknown, reserved or deleted name, nor for a legacy tenant's name without legacy/" do
    tenant("web")
    [ tenant_path("nope"), tenant_path("fleet"), legacy_tenant_path("web"), legacy_tenant_path("nope"), tenant_path("network"), tenant_path("host"), "/tenants/legacy",
      "/tenants/Fleet", "/tenants/legacy/fleet/x", "/tenants/%3Cscript%3E" ].each do |path|
      get path
      expect(response).to have_http_status(:not_found), path
    end
    Tenant.find_by!(key: "legacy/homealert").update!(deleted_at: Time.current)
    get legacy_tenant_path("homealert")
    expect(response).to have_http_status(:not_found)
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
      expect(flash[:notice]).to eq("Writing tenant web's root. The worker is opening the pull request and planning it.")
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
      get tenant_path("ci")
      expect(facts).to include("Terraform root" => "tf-config/tenants/ci", "State" => "tenants/ci")
      expect(page.at_css("main a.btn[href='#{new_vm_request_path(tenant: 'ci')}']").text).to eq("Request VM")
      expect(page.at_css("#request_refused")).to be_nil
      delete = page.at_css("section#delete")
      expect(delete.text.squish).to include("its VLAN device and its port group, and its root folder tf-config/tenants/ci/.", "The empty state object stays in the bucket.")
      expect(page.at_css(".callout-note")).to be_nil # no legacy tenant called ci

      ci.update!(state: "deleting", interface_identifier: nil, unassigned_at: Time.current, root_resources: 2, root_checked_at: Time.utc(2026, 12, 14, 9, 30))
      get tenant_path("ci")
      delete = page.at_css("section#delete")
      expect(delete.text.squish).to include("A change removes its VLAN device (network project), then its port group (host root), and deletes its root's files in tf-config/tenants/ci/, " \
                                            "under one approval. The worker first checks that the root's state holds no resource.")
      expect(delete.at_css("#root_state").text.squish).to eq("Its root's state held 2 resources when the worker last checked it (14 Dec 09:30 UTC): retire or move them out, then continue deleting it again.")
    end

    it "shows a creating tenant's root, written by change 1, and Request VM off until it's ready" do
      made = change(state: "applied", files: tenant_files("ci"))
      tenant("ci", state: "creating", change_request: made, root_written: true)
      get tenant_path("ci")
      expect(facts).to include("Terraform root" => "tf-config/tenants/ci", "State" => "tenants/ci")
      expect(page.at_css("button[aria-disabled=true][aria-describedby=request_refused]").text).to eq("Request VM")
      expect(page.at_css("#request_refused").text.squish).to include("Request VM opens when tenant ci is ready", "Its port group, VLAN device and empty root tf-config/tenants/ci are applied.")
    end
  end

  describe "Create tenant" do
    it "takes a name and a posture, and shows what each posture creates, its root included, and how it's made" do
      get new_tenant_path
      expect(response.headers["Cache-Control"]).to include("no-store")
      field = page.at_css("input#tenant_request_name")
      expect(field.attributes.slice("maxlength", "pattern", "required").transform_values(&:value)).to eq("maxlength" => "24", "pattern" => "[a-z][a-z0-9-]{0,23}", "required" => "required")
      expect(field["aria-describedby"]).to eq("tenant_request_name_hint")
      expect(page.at_css("#tenant_request_name_hint").text).to include("Not legacy, network, host or new, and not starting legacy-.")
      # The legacy-namesake notes sit in a polite live region, so one shown as the name is typed is announced.
      expect(page.at_css("[data-posture-preview-target=legacy]").parent["aria-live"]).to eq("polite")
      expect(page.at_css("select")).to be_nil # never a project or legacy tenant to convert
      expect(page.css("input[name='tenant_request[posture]']").pluck("value")).to eq(%w[public protected private])
      expect(page.at_css("input[name='tenant_request[posture]'][checked]")["value"]).to eq("protected")
      previews = page.css("[data-posture-preview-target=preview]")
      expect(previews.map { [ _1["data-posture"], _1["hidden"].nil? ] }).to eq([ [ "public", false ], [ "protected", true ], [ "private", false ] ]) # the chosen one shown
      expect(previews[1].text.squish).to include("2701, the next free in 2701–2799", "10.27.192.0/28: gateway 10.27.192.1, 13 VM addresses 10.27.192.2–10.27.192.14",
                                                 "Port group t_<name> on vSwitch0", "VLAN device on igb1", "alias opw_t_<name>",
                                                 "tf-config/tenants/<name>/, state prefix tenants/<name>: backend.tf, providers.tf, variables.tf and the provider lock, generated by the console, with no VMs yet")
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
      expect(flash[:notice]).to eq("Creating tenant web. The worker is opening the pull request and planning its three roots.")
      expect(Tenant.find_by!(key: "web")).to have_attributes(posture: "private", vlan_id: 2901, state: "creating", root: "tf-config/tenants/web")
      expect(created).to have_attributes(roots: %w[web host network], paths: include("tf-config/tenants/web/providers.tf"))

      get new_tenant_path
      expect(page.at_css(".notice-alert").text.squish).to eq("Can't create a tenant now. Tenant web is still being created: create one tenant at a time.")
      button = page.at_css("button[aria-disabled=true]")
      expect(button.text).to eq("Open pull request")
      expect(button["type"]).to eq("button")
      expect(button["aria-describedby"]).to eq("tenant_request_refused")
      get tenants_path
      expect(page.css("a[href^='#{new_tenant_path}']")).to be_empty
      expect(page.at_css("#create_tenant_refused").text).to include("Tenant web is still being created")

      Tenant.networked.update_all(state: "ready")
      ChangeRequest.update_all(state: "applied")
      post tenants_path, params: { tenant_request: { name: "web", posture: "public" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css(".notice-alert")).to be_nil # the name's refusal is under its field
      expect(page.at_css("#tenant_request_name_error").text).to eq("web is a tenant already (ready). A new name can match a legacy tenant's, never another new tenant's.")
      field = page.at_css("input#tenant_request_name")
      expect(field.attributes.slice("aria-invalid", "aria-describedby", "value").transform_values(&:value))
        .to eq("aria-invalid" => "true", "aria-describedby" => "tenant_request_name_hint tenant_request_name_error", "value" => "web")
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
      expect(page.at_css("#create_tenant_refused").text).to include("doesn't list tenants/")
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
      expect(page.css("label.posture-choice .hint").map(&:text).first).to eq(full)
      post tenants_path, params: { tenant_request: { name: "web", posture: "public" } }
      expect(page.at_css("#tenant_request_posture_error").text).to eq(full)
      expect(ChangeRequest.count).to eq(0)
    end
  end
end
