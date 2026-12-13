require "rails_helper"

# Projects and a project's page (PROJECT-PAGES, FR-6.7, FR-S.7, FR-1.2; mockups projects.html, project*.html): the list,
# each tab of a ready, a creating and a legacy project, and Request VM refused while the tenant isn't ready.
RSpec.describe "Projects", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def text = page.text.squish

  def vm(name, project: "fleet", network: "protected", **attributes)
    Instance.create!(project:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40,
                     network:, dns_name: "#{name}-vm.hostilecity.net", observed_at: 1.hour.ago, **attributes)
  end

  def tenant(project = "fleet", posture: "protected", vlan: 2701, subnet: "10.27.192.0/28", state: "ready", **attributes)
    Tenant.create!(project:, posture:, vlan_id: vlan, subnet:, state:, interface_identifier: ("opt9" if state == "ready"), **attributes)
  end

  # Saved without the file checks, which other specs cover: these only need the rows the page reads.
  def change(project: "network", kind: "tenant", state: "applied", files: [ {} ], merged: true, target_path: nil, **attributes)
    ChangeRequest.new(project:, title: "#{kind} change", kind:, state:, files:, merge_sha: ("d" * 40 if merged), merged_at: (2.days.ago if merged),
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

  def tenant_files(project, step = "create") = [ { "tenants" => { "project" => project, "step" => step, "entries" => [ { "project" => project } ] } } ]

  def facts = page.css(".project-facts > div").to_h { [ _1.at_css("dt").text, _1.at_css("dd").text.squish ] }

  def rail = page.css("ul[aria-label='Project health'] a.signal").map { _1.xpath("./span").map { |s| s.text.squish } }

  describe "the list" do
    it "lists each project with its tenant or Legacy, the VMs to move, and the room left" do
      tenant("fleet", change_request: change(files: tenant_files("fleet")))
      creating = change(state: "waiting_for_approval", files: tenant_files("homealert"), merged: false)
      tenant("homealert", posture: "private", vlan: 2901, subnet: "10.29.192.0/28", state: "creating", change_request: creating)
      vm("fleet", network: "tenant")
      vm("sandbox")
      vm("security", project: "homealert", network: "public")
      vm("console", project: "platform", protected: true)
      vm("lb", project: "platform")

      get projects_path
      expect(page.at_css("h1").text).to eq("Projects")
      expect(page.at_css("main a.btn[href='#{new_tenant_path}']")).to be_nil # homealert's tenant is being created: one at a time
      expect(page.at_css("#create_tenant_refused").text).to include("Tenant homealert is still being created")
      expect(page.at_css("#projects_heading").text).to eq("4 projects, 2 tenants")
      rows = page.css("section[aria-labelledby=projects_heading] tbody tr").map { _1.css("td").map { |td| td.text.squish } }
      expect(rows).to eq([ [ "homealert", "Private", "2901", "10.29.192.0/28", "0 of 13", "Waiting for you, change ##{creating.id}" ],
                           [ "fleet", "Protected", "2701", "10.27.192.0/28", "1 of 13", "Ready" ],
                           [ "shadetree Legacy", "Legacy · 0 VMs", "Create tenant later" ],
                           [ "platform Legacy", "Legacy, on the protected /24 · 2 VMs", "Create tenant later" ] ])
      expect(page.at_css("a[href='#{project_path('fleet')}']").text).to eq("fleet")

      moves = page.css("section[aria-labelledby=move_heading] tbody tr").map { _1.css("td").map { |td| td.text.squish } }
      expect(moves).to eq([ [ "Public", "10.28.0.0/24", "Project homealert, tenant waiting for you: security", "Move from each VM's Settings" ],
                            [ "Protected", "10.27.0.0/24", "Project fleet, which has a tenant: sandbox Project platform, no tenant yet: console, lb And image builds, until an images tenant exists",
                              "Move from each VM's Settings; the console last" ],
                            [ "Private", "10.29.0.0/24", "None", "Empty: retire it in OPNsense when you're ready" ] ])
      expect(page.css("section[aria-labelledby=room_heading] dd").map { _1.text.squish }).to eq([ "99 of 99 VLANs free (2801–2899), 10.28.192.0/20",
                                                                                                    "98 of 99 VLANs free (2701–2799), 10.27.192.0/20",
                                                                                                    "98 of 99 VLANs free (2901–2999), 10.29.192.0/20" ])
    end

    it "offers Create tenant while one can be made, and leaves it out once every project has one" do
      get projects_path
      expect(page.at_css("main a.btn[href='#{new_tenant_path}']").text).to eq("Create tenant")
      expect(page.at_css("tbody a[href='#{new_tenant_path(project: 'platform')}']").text).to eq("Create tenant")
      expect(page.at_css("#create_tenant_refused")).to be_nil
      Projects.vm.each_with_index { |project, i| tenant(project, vlan: 2701 + i, subnet: "10.27.192.#{i * 16}/28") }
      get projects_path
      expect(page.at_css("a[href='#{new_tenant_path}']")).to be_nil
    end

    it "reads the list and a project's page in the same number of queries, however many VMs" do
      tenant("fleet", change_request: change(files: tenant_files("fleet")))
      count = lambda do |path|
        queries = 0
        counter = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/) }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get path }
        queries
      end
      vm("one", network: "tenant")
      vm("two")
      few = [ projects_path, project_path("fleet"), project_path("fleet", tab: "access"), project_path("fleet", tab: "backups") ].map { count.(_1) }
      8.times { |i| vm("vm#{i}", network: i.even? ? "tenant" : "protected") }
      expect([ projects_path, project_path("fleet"), project_path("fleet", tab: "access"), project_path("fleet", tab: "backups") ].map { count.(_1) }).to eq(few)
    end
  end

  describe "a ready project" do
    let!(:made) { change(files: tenant_files("fleet")) }
    let!(:fleet_tenant) { tenant("fleet", change_request: made) }
    let(:run) { Run.create!(job_type: "plan", parameters: { "project" => "fleet" }, project: "fleet", state: "succeeded", **Run.starter_columns(Audit::SYSTEM)) }
    let!(:fleet) { vm("fleet", network: "tenant") }
    let!(:sandbox) { vm("sandbox", ipv4: "10.27.0.22") }

    before do
      InstanceService.create!(project: "fleet", name: "sandbox", state: "generated", commit_sha: "a" * 40, synced_at: Time.current,
                              services: { "backup_agent" => { "method" => "pg_dump", "interval" => "daily", "at" => "03:00", "databases" => [ "fleet_production" ] } })
      ServiceCheck.create!(project: "fleet", name: "sandbox", run:, state: "failed", checked_at: 1.hour.ago)
      BackupCheck.create!(project: "fleet", name: "sandbox", kind: "status", state: "ok", summary: "Last dump today, 412 MB.", checked_at: 2.hours.ago)
      BackupCheck.create!(project: "fleet", name: "sandbox", kind: "restore_test", state: "ok", summary: "Passed: 18 tables.", checked_at: 1.day.ago)
    end

    it "shows the header, the rail and the VMs tab, with Request VM fixed to the project" do
      vm("web", project: "shadetree", network: "public")
      get project_path("fleet")
      expect(response).to have_http_status(:ok)
      expect(page.at_css("h1").text).to eq("fleet")
      expect(page.at_css("main a[href='#{projects_path}']").text).to eq("Projects")
      expect(text).to include("Ready Protected")
      expect(facts).to eq("Tenant" => "VLAN 2701, 10.27.192.0/28", "Gateway" => "10.27.192.1", "Since" => "Change ##{made.id}, #{made.merged_at.utc.strftime('%-d %b')}",
                          "OPNsense interface" => "t_fleet, opt9", "Terraform root" => "tf-config/projects/fleet")
      expect(page.at_css("a.btn[href='#{new_vm_request_path(project: 'fleet')}']").text).to eq("Request VM")
      expect(page.at_css("#request_refused")).to be_nil
      expect(rail).to eq([ [ "VMs", "1 of 13", "1 still on a legacy /24" ], # addresses used in the /28
                           [ "Needs attention", "1 instance (needs attention)", "sandbox: services check failed" ],
                           [ "Changes", "None waiting", "Nothing needs you" ],
                           [ "Access", "0 grants in, 0 out", "Enforced by OPNsense" ],
                           [ "Backups", "Up to date", "1 of 2 VMs has a policy" ] ])
      expect(page.css("ul[aria-label='Project health'] a").pluck("href")).to eq(%w[vms vms activity access backups].map { project_path("fleet", tab: _1) })
      expect(page.css("nav.tab-bar a").map { _1.text.squish }).to eq([ "VMs1 (1 needs attention)", "Access", "Activity", "Backups" ])
      expect(page.at_css("nav.tab-bar a[aria-current=page]").text.squish).to start_with("VMs")

      expect(page.css("table.inst-table thead th").map { _1.text.squish }).to eq([ "Name", "Status", "Needs attention", "Size", "Address", "OS and image", "Network", "Actions" ])
      expect(page.css("td.c-name a").map(&:text)).to eq(%w[sandbox fleet]) # attention first
      expect(page.css("td.c-name .inst-sub")).to be_empty
      expect(page.css("td.c-net").map { _1.text.squish }).to eq([ "Legacy protected /24 Move from Settings", "Tenant fleet In its /28" ])
      expect(page.at_css("td.c-net a")["href"]).to eq(instance_path(sandbox, tab: "settings", anchor: "move_heading"))
      expect(text).to include("sandbox is still on the legacy protected /24", "it gets a new address in 10.27.192.0/28")
      expect(page.at_css("a[href='#{instances_path(project: 'fleet')}']").text).to eq("Open in Instances")
      expect(page.at_css("section#delete h2").text).to eq("Delete tenant fleet")
      expect(text).not_to include("web")
    end

    it "shows the Access tab: ports in, grants out and egress, and inside the tenant" do
      vm("web", project: "shadetree", network: "public")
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
      access("gone", tenant: "shadetree", exposures: { "x" => { "ports" => [ "9" ], "protocol" => "UDP" } }, grants: [ { "id" => "g8", "exposure" => "x", "from" => "tenant", "source" => "fleet" } ])
      change(kind: "access", target_path: Generated::AccessFile.path_for("deleted"), files: [ { "access" => { "name" => "deleted", "state" => nil } } ]) # a file the last change deleted

      get project_path("fleet", tab: "access")
      expect(page.at_css("nav.tab-bar a[aria-current=page]").text.squish).to eq("Access")
      inbound = page.css("section[aria-labelledby=access_in_heading] tbody tr").map { _1.css("td").map { |td| td.text.squish } }
      expect(inbound).to eq([ [ "fleet 443/tcp", "https", "Nobody yet", "fleet's Access" ],
                              [ "sandbox 5432/tcp", "postgres", "Legacy protected /24 Tenant shadetree lb, on the legacy protected /24 The internet, WAN port 15432", "sandbox's Access" ] ])
      expect(page.at_css("section[aria-labelledby=access_in_heading] a[href='#{project_path('shadetree')}']").text).to eq("shadetree")
      outbound = page.css("section[aria-labelledby=access_out_heading] tbody tr").map { _1.css("td").first(2).map { |td| td.text.squish } }
      expect(outbound).to eq([ [ "gone (retired), x From tenant fleet", "9/udp" ],
                               [ "web (shadetree), http From tenant fleet", "80/tcp" ],
                               [ "web (shadetree), http From sandbox (legacy /24)", "80/tcp" ],
                               [ "github (OPNsense alias) From tenant fleet", "443/tcp" ],
                               [ "smtp_relay (OPNsense alias) From sandbox (legacy /24); becomes tenant fleet's once it moves", "587/tcp" ] ])
      expect(text).to include("fleet's VMs reach each other freely; no grant is needed. sandbox joins them once it moves from its legacy /24.")
      expect(rail[3]).to eq([ "Access", "4 grants in, 5 out", "Enforced by OPNsense" ])
    end

    it "shows the Activity tab: its newest changes and runs, and how many need you" do
      waiting = change(project: "fleet", kind: "resize", state: "waiting_for_approval", merged: false, target_path: "tf-config/projects/fleet/instance_fleet.tf")
      failed = change(project: "fleet", kind: "resize", state: "failed", target_path: "tf-config/projects/fleet/instance_sandbox.tf")
      grant = access("sandbox", network: "protected", tenant: nil)
      change(project: "shadetree", kind: "resize", state: "applied", target_path: "tf-config/projects/shadetree/instance_web.tf")
      run
      get project_path("fleet", tab: "activity")
      expect(page.at_css("nav.tab-bar a[aria-current=page]").text.squish).to eq("Activity2 (2 need you)")
      changes = page.css("section[aria-labelledby=changes_heading] .feed-row a").map(&:text)
      expect(changes).to eq([ grant, failed, waiting, made ].map { "Change ##{_1.id}" })
      expect(text).to include("Failed, merged: plan again", "Waiting for approval")
      expect(page.css("section[aria-labelledby=runs_heading] .feed-row a").map(&:text)).to eq([ run.title ])
      expect(page.css("a[href='/activity?project=fleet']").map(&:text)).to eq([ "All of fleet's runs" ])
      expect(rail[2]).to eq([ "Changes", "2 need you (needs attention)", "##{waiting.id} waiting; ##{failed.id} apply failed" ])
    end

    it "shows the Backups tab: each VM's policy, latest check and restore test" do
      get project_path("fleet", tab: "backups")
      rows = page.css("section[aria-labelledby=backups_heading] tbody tr").map { _1.css("td").map { |td| td.text.squish } }
      expect(rows[0]).to eq([ "fleet", "No policy", "Not backed up", "None", "Add a policy" ])
      expect(rows[1][0..1]).to eq([ "sandbox", "pg_dump daily at 03:00 UTC fleet_production" ])
      expect(rows[1][2]).to start_with("Last dump today, 412 MB. Checked")
      expect(rows[1][3]).to start_with("Passed: 18 tables.")
      expect(page.at_css("a[href='#{instance_path(sandbox, tab: 'backups')}']")).to be_present
    end

    it "reads each Backups and attention level on the rail" do
      BackupCheck.create!(project: "fleet", name: "sandbox", kind: "status", state: "waiting", summary: "No backup yet.", checked_at: 1.minute.ago)
      ServiceCheck.delete_all
      get project_path("fleet")
      expect(rail[1]).to eq([ "Needs attention", "1 instance (needs attention)", "sandbox: backups waiting" ])
      expect(rail[4]).to eq([ "Backups", "Waiting (needs attention)", "1 of 2 VMs has a policy" ])
      BackupCheck.create!(project: "fleet", name: "sandbox", kind: "status", state: "problem", summary: "Overdue.", checked_at: Time.current)
      get project_path("fleet")
      expect(rail[4]).to eq([ "Backups", "Problem (needs attention)", "1 of 2 VMs has a policy" ])
      BackupCheck.delete_all
      get project_path("fleet")
      expect(rail[1]).to eq([ "Needs attention", "None", "Every instance is fine" ])
      expect(rail[4]).to eq([ "Backups", "Not checked yet", "1 of 2 VMs has a policy" ])
      InstanceService.delete_all
      sandbox.update!(power_state: "off")
      get project_path("fleet")
      expect(rail[1]).to eq([ "Needs attention", "1 instance (needs attention)", "sandbox: stopped" ])
      expect(rail[4]).to eq([ "Backups", "No policies", "0 of 2 VMs have a policy" ])
    end

    it "refuses Request VM on a full tenant" do
      allow_any_instance_of(ProjectPage).to receive(:vm_count).and_return(Tenants::VM_ADDRESSES)
      get project_path("fleet")
      expect(page.at_css("button[aria-disabled=true][aria-describedby=request_refused]").text).to eq("Request VM")
      expect(page.at_css("#request_refused").text.squish).to include("Tenant fleet is full", "room for 13 VMs")
      expect(rail[0]).to eq([ "VMs", "13 of 13 (needs attention)", "1 still on a legacy /24" ])
    end
  end

  describe "a creating project" do
    let!(:first) { change(state: "waiting_for_approval", files: tenant_files("homealert"), merged: false) }
    let!(:homealert) { tenant("homealert", posture: "private", vlan: 2901, subnet: "10.29.192.0/28", state: "creating", change_request: first) }

    before { vm("security", project: "homealert", network: "public", power_state: "off") }

    it "refuses Request VM with why and the change, leaves the rail out, and lists the VM waiting to move" do
      get project_path("homealert")
      expect(text).to include("Waiting for you Private")
      expect(facts).to include("Change" => "Change ##{first.id}, opened #{first.created_at.utc.strftime('%-d %b %H:%M UTC')}", "OPNsense interface" => "Not assigned")
      expect(page.at_css("a[href^='#{new_vm_request_path}']")).to be_nil
      expect(page.at_css("button[aria-disabled=true]").text).to eq("Request VM")
      callout = page.at_css("#request_refused").text.squish
      expect(callout).to include("Request VM opens when tenant homealert is ready", "Its first change, for its port group and VLAN device, is change ##{first.id} (waiting for approval).")
      expect(page.at_css("ul[aria-label='Project health']")).to be_nil
      expect(page.at_css("td.c-net").text.squish).to eq("Legacy public /24 Moves once the tenant is ready")
      expect(text).to include("Once the tenant is ready, a VM requested here takes the next free address in 10.29.192.0/28.")
      expect(page.at_css("section#delete h2").text).to eq("Clear tenant homealert")

      first.update!(state: "applied", merge_sha: "e" * 40, merged_at: Time.current)
      get project_path("homealert")
      expect(text).to include("Creating Private")
      expect(page.at_css("#request_refused").text.squish).to include("The worker is assigning the OPNsense interface", "change ##{first.id} (applied)")

      second = change(state: "proposing", files: tenant_files("homealert", "assign"), merged: false)
      homealert.update!(assign_change_request: second, interface_identifier: "opt12")
      get project_path("homealert")
      expect(page.at_css("#request_refused").text.squish).to include("Its second change, for DHCP, the alias and the rules, is change ##{second.id} (proposing).")
    end

    it "says the assignment waits for the owner, and a deletion under way" do
      homealert.update!(state: "awaiting_assignment", vlan_device: "vlan03", note: "OPNsense refused: no privilege.")
      get project_path("homealert")
      expect(text).to include("Waiting for you")
      expect(page.at_css("#request_refused").text.squish).to include("assign the VLAN device vlan03 with description t_homealert and address 10.29.192.1/28",
                                                                    "OPNsense refused: no privilege.")
      first.update!(state: "applied")
      homealert.update!(state: "deleting", note: nil)
      get project_path("homealert")
      expect(text).to include("Deleting Private")
      expect(page.at_css("#request_refused").text.squish).to include("Tenant homealert is being deleted")
      expect(page.at_css("#request_refused a[href='#{project_path('homealert', anchor: 'delete')}']")).to be_present
      dropping = change(state: "proposing", files: tenant_files("homealert", "drop"), merged: false)
      homealert.update!(delete_change_request: dropping)
      get project_path("homealert")
      expect(page.at_css("#request_refused a[href='#{change_request_path(dropping)}']").text).to eq("change ##{dropping.id}")
    end

    it "refuses the request form by its address, with the reason before the form" do
      get new_vm_request_path(project: "homealert")
      alert = page.at_css(".notice-alert[role=alert]")
      expect(alert.text.squish).to include("homealert can't take a VM now.", "has a tenant that isn't ready yet (creating)")
      expect(alert.at_css("a")["href"]).to eq(project_path("homealert"))
      expect(page.at_css("select#vm_request_project")).to be_present
    end
  end

  describe "the assignment's hand step" do
    let!(:first) { change(files: tenant_files("homealert")) }
    let!(:homealert) do
      tenant("homealert", posture: "private", vlan: 2901, subnet: "10.29.192.0/28", state: "awaiting_assignment", change_request: first,
                          vlan_device: "vlan03", note: "OPNsense refused the assignment: no privilege.")
    end

    it "takes the identifier OPNsense gave it and checks it, or tries again, one run at a time" do
      get project_path("homealert")
      form = page.at_css("#request_refused form#assign")
      expect(form["action"]).to eq(assign_project_tenant_path("homealert"))
      field = form.at_css("input#assign_interface")
      expect(form.at_css("label[for=assign_interface]").text).to eq("Identifier OPNsense gave it")
      expect(field["pattern"]).to eq("opt[0-9]+")
      expect(field["aria-describedby"]).to eq("assign_interface_hint")
      expect(form.css("button[name=step]").map { [ _1["value"], _1.text ] }).to eq([ %w[verify I've\ assigned\ it], [ "assign", "Try again" ] ])

      post assign_project_tenant_path("homealert"), params: { step: "verify", interface: "eth0" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#assign_interface_error").text).to include("Must be the identifier OPNsense gave the interface, such as opt9")
      expect(page.at_css("input#assign_interface")["autofocus"]).to eq("autofocus")
      expect(page.at_css("input#assign_interface")["aria-describedby"]).to eq("assign_interface_hint assign_interface_error")
      expect(page.at_css(".notice-alert a[href='#assign']")).to be_present
      expect(Run.count).to eq(0)

      post assign_project_tenant_path("homealert"), params: { step: "verify", interface: " opt12 " }
      run = Run.sole
      expect(run.parameters).to eq("project" => "homealert", "step" => "verify", "interface" => "opt12")
      expect(response).to redirect_to(run_path(run))
      expect(flash[:notice]).to eq("Checking t_homealert in OPNsense.")

      post assign_project_tenant_path("homealert"), params: { step: "assign" } # one at a time
      expect(response).to redirect_to(project_path("homealert", anchor: "assign"))
      expect(flash[:alert]).to start_with("Tenant homealert can't take that step now")

      run.update!(state: "failed", failure_reason: "refused")
      post assign_project_tenant_path("homealert"), params: { step: "assign", interface: "opt99" }
      again = Run.order(:id).last
      expect(again.parameters).to eq("project" => "homealert", "step" => "assign")
      expect(flash[:notice]).to eq("Assigning t_homealert in OPNsense again.")

      post assign_project_tenant_path("homealert"), params: { step: "sideways" }
      expect(response).to redirect_to(project_path("homealert", anchor: "assign"))
      post assign_project_tenant_path("platform"), params: { step: "assign" }
      expect(response).to redirect_to(projects_path)
    end

    it "offers Try again beside a creating tenant whose last assignment failed" do
      homealert.update!(state: "creating", note: nil)
      get project_path("homealert")
      expect(page.at_css("form#assign")).to be_nil
      Run.create!(job_type: "tenant_assign", parameters: { "project" => "homealert", "step" => "assign" }, project: "homealert", state: "failed", failure_reason: "error", **Run.starter_columns(Audit::SYSTEM))
      get project_path("homealert")
      form = page.at_css("#request_refused form#assign")
      expect(form.at_css("input#assign_interface")).to be_nil
      expect(form.css("button").map(&:text)).to eq([ "Try again" ])
    end
  end

  describe "a legacy project" do
    let!(:console) { vm("console", project: "platform", protected: true) }

    before do
      vm("lb", project: "platform")
      Run.create!(job_type: "plan", parameters: { "project" => "platform" }, project: "platform", state: "running", **Run.starter_columns(Audit::SYSTEM))
    end

    it "says it has no tenant, offers Create tenant, and reads every tab" do
      get project_path("platform")
      expect(text).to include("Legacy", "Planning now.")
      expect(facts).to eq("Network" => "Legacy protected /24, 10.27.0.0/24", "VMs" => "2", "Terraform root" => "tf-config/projects/platform")
      expect(page.at_css("main a.btn-outline[href='#{new_tenant_path(project: 'platform')}']").text).to eq("Create tenant")
      callout = page.at_css("#request_refused").text.squish
      expect(callout).to include("platform has no tenant yet", "then move lb into it from its Settings tab, and the console last, which gives each a new address.")
      expect(page.at_css("ul[aria-label='Project health']")).to be_nil
      expect(page.css("td.c-net").map { _1.text.squish }).to eq([ "Legacy protected /24 Moves last, from Settings", "Legacy protected /24 Moves once the project has a tenant" ])
      expect(page.at_css("section#delete")).to be_nil

      get project_path("platform", tab: "access")
      expect(text).to include("platform has no tenant: its VMs share their legacy /24s", "None of platform's VMs exposes a port on main",
                              "No other project's VM grants platform access. platform may reach no OPNsense alias outbound.")
      get project_path("platform", tab: "activity")
      expect(text).to include("No changes yet.")
      expect(page.css("section[aria-labelledby=runs_heading] .feed-row").size).to eq(1)
      get project_path("platform", tab: "backups")
      expect(page.css("section[aria-labelledby=backups_heading] tbody tr").size).to eq(2)
    end

    it "refuses the request form by its address" do
      get new_vm_request_path(project: "platform")
      expect(page.at_css(".notice-alert[role=alert]").text.squish).to include("platform can't take a VM now.", "has no tenant yet")
    end

    it "lists a VM no plan has placed as not recorded" do
      console.update!(network: nil)
      get project_path("platform")
      expect(page.css("td.c-net").first.text.squish).to eq("Not recorded Created before the console")
    end
  end

  it "says a project with no VMs has none, on each tab" do
    get project_path("shadetree")
    expect(text).to include("No VMs in shadetree yet")
    expect(facts["Network"]).to eq("No VMs yet")
    expect(page.at_css("a[href='#{instances_path(project: 'shadetree')}']")).to be_nil
    get project_path("shadetree", tab: "backups")
    expect(text).to include("No VMs in shadetree yet.")
    get project_path("shadetree", tab: "nope")
    expect(page.at_css("nav.tab-bar a[aria-current=page]").text.squish).to eq("VMs")
  end

  it "sends the tenant's old page to its card on the project's page" do
    get "/projects/fleet/tenant"
    expect(response).to redirect_to(project_path("fleet", anchor: "delete"))
    expect(response).to have_http_status(:moved_permanently)
    get "/projects/nope/tenant"
    expect(response).to have_http_status(:not_found)
  end

  it "has no page for a name outside config/console.yml" do
    [ "network", "host", "nope", "<script>" ].each do |name|
      get project_path(name)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "Create tenant" do
    it "offers each project without a tenant, the posture, and what each posture creates" do
      tenant("fleet")
      get new_tenant_path(project: "platform")
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(page.css("select#tenant_request_project option").map(&:text)).to eq(%w[homealert shadetree platform])
      expect(page.at_css("select#tenant_request_project option[selected]").text).to eq("platform")
      expect(page.css("input[name='tenant_request[posture]']").pluck("value")).to eq(%w[public protected private])
      expect(page.at_css("input[name='tenant_request[posture]'][checked]")["value"]).to eq("protected")
      previews = page.css("[data-posture-preview-target=preview]")
      expect(previews.map { [ _1["data-posture"], _1["hidden"].nil? ] }).to eq([ [ "public", false ], [ "protected", true ], [ "private", false ] ]) # the chosen one shown
      expect(previews[1].text.squish).to include("2702, the next free in 2701–2799", "10.27.192.16/28: gateway 10.27.192.17, 13 VM addresses 10.27.192.18–10.27.192.30",
                                                 "Port group t_platform on vSwitch0", "VLAN device on igb1", "alias opw_t_platform")
      expect(previews[0].text.squish).to include("2801", "Public's uplink is a direct cable")
      expect(page.at_css("button[type=submit]")["disabled"]).to be_nil

      get new_tenant_path(project: "fleet") # has one: the first without a tenant instead
      expect(page.at_css("select#tenant_request_project option[selected]").text).to eq("homealert")
    end

    it "opens change 1 and goes to it, and says why it can't" do
      post tenants_path, params: { tenant_request: { project: "platform", posture: "private" } }
      created = ChangeRequest.find_by!(kind: "tenant")
      expect(response).to redirect_to(change_request_path(created))
      expect(flash[:notice]).to eq("Creating tenant platform. The worker is opening the pull request and planning both roots.")
      expect(Tenant.find_by!(project: "platform")).to have_attributes(posture: "private", vlan_id: 2901, state: "creating")

      get new_tenant_path
      expect(page.at_css(".notice-alert").text.squish).to eq("Can't create a tenant now. Tenant platform is still being created: create one tenant at a time.")
      button = page.at_css("button[aria-disabled=true]")
      expect(button.text).to eq("Open pull request")
      expect(button["type"]).to eq("button")
      expect(button["aria-describedby"]).to eq("tenant_request_refused")
      expect(page.at_css("#tenant_request_refused")).to be_present
      # Projects and a legacy project's page don't offer it meanwhile, and say why.
      get projects_path
      expect(page.css("a[href^='#{new_tenant_path}']")).to be_empty
      expect(page.at_css("#create_tenant_refused").text).to include("Tenant platform is still being created")
      expect(page.text).to include("Create tenant later")
      get project_path("shadetree")
      expect(page.css("a[href^='#{new_tenant_path}']")).to be_empty
      expect(page.at_css("#request_refused").text.squish).to include("Create one, once it can be (Tenant platform is still being created: create one tenant at a time)")

      post tenants_path, params: { tenant_request: { project: "fleet", posture: "public" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(Tenant.count).to eq(1)

      Tenant.update_all(state: "ready")
      ChangeRequest.update_all(state: "applied")
      post tenants_path, params: { tenant_request: { project: "fleet", posture: "sideways" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css(".notice-alert").text).to include("Posture must be public, protected, or private")
      post tenants_path, params: { tenant_request: "nope" }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "refuses a full posture, an open tenants-file change, and a create that another beat to the file" do
      allow(Tenant).to receive(:allocate!).and_raise(ArgumentError, "every private VLAN ID (2901-2999) is taken")
      post tenants_path, params: { tenant_request: { project: "platform", posture: "private" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css(".notice-alert").text).to include("Every private VLAN ID (2901-2999) is taken.")
      allow(Tenant).to receive(:allocate!).and_call_original

      open = change(kind: "tenant", state: "waiting_for_approval", merged: false, files: tenant_files("fleet", "drop"), target_path: Generated::TenantsFile::PATH)
      post tenants_path, params: { tenant_request: { project: "platform", posture: "private" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css(".notice-alert").text).to include("Change ##{open.id} for the tenants file is still open.")
      open.update!(state: "rejected")

      allow(ChangeRequest).to receive(:propose!).and_raise(ActiveRecord::RecordNotUnique)
      post tenants_path, params: { tenant_request: { project: "platform", posture: "private" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css(".notice-alert").text).to include("Another tenant change was opened just now")
      expect(Tenant.count).to eq(0) # the VLAN and /28 it held went back with the transaction
    end

    it "says a posture is full, and when every project has a tenant" do
      allow(Tenant).to receive(:next_free).and_call_original
      allow(Tenant).to receive(:next_free).with("public").and_return(nil)
      allow(Tenant).to receive(:next_free).with("protected").and_return(nil)
      get new_tenant_path
      expect(page.at_css("[data-posture=public]").text.squish).to include("Public is full")
      expect(page.css("input[name='tenant_request[posture]'][disabled]").pluck("value")).to eq(%w[public protected])
      expect(page.at_css("input[name='tenant_request[posture]'][checked]")["value"]).to eq("private") # the first with room
      expect(page.text).to include("Full: no VLAN ID or /28 left in its range.")

      Projects.vm.each_with_index { |project, i| tenant(project, vlan: 2701 + i, subnet: "10.27.192.#{i * 16}/28") }
      get new_tenant_path
      expect(text).to include("Every project has a tenant.")
    end
  end
end
