require "rails_helper"

# Instances (P1-IMPORT, FR-1.2; mockup instances.html).
RSpec.describe "Instances", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def rows = page.css("tbody tr").map { |tr| tr.css("td").map { _1.text.squish } }

  def instance(**attributes)
    Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, power_state: "on", num_cpus: 2,
                     memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.21", dns_name: "fleet-vm.example.net", os: "Debian 13",
                     observed_at: Time.utc(2026, 12, 4, 14, 2), **attributes)
  end

  it "lists each tenant's instances with status, size, address, OS and protection, and when they were observed" do
    instance(family: "debian13")
    instance(tenant: "legacy/platform", name: "lb", address: "module.lb", num_cpus: 1, memory_mb: 1024, disk_gb: 20, protected: true, dns_name: "lb.example.net")
    instance(name: "sandbox", address: "module.sandbox", power_state: "off", memory_mb: 1536, ipv4: nil)
    instance(name: "newbox", address: "module.newbox", in_state: false, power_state: nil, num_cpus: nil, ipv4: nil, dns_name: nil, os: nil)
    instance(name: "orphan", address: "module.orphan", in_git: false, power_state: "suspended")
    instance(name: "unknown", address: "module.unknown", power_state: nil)
    instance(name: "paused", address: "module.paused", power_state: "suspended")
    instance(name: "gone", address: "module.gone", removed_at: Time.current)
    get instances_path
    expect(response).to have_http_status(:ok)
    expect(rows.map(&:first)).to eq([ "newbox fleet (Legacy) Legacy", "orphan fleet (Legacy) Legacy", "paused fleet (Legacy) Legacy", "sandbox fleet (Legacy) Legacy",
                                      "unknown fleet (Legacy) Legacy", "fleet fleet (Legacy) Legacy", "lb Protected: can't be retired or shrunk platform (Legacy) Legacy" ])
    expect(rows[5]).to eq([ "fleet fleet (Legacy) Legacy", "Running", "None", "2 vCPU, 4 GB memory, 40 GB disk", "fleet-vm.example.net 192.0.2.21", "Debian 13", "Not installed", "Resize Services Retire" ])
    expect(rows.map(&:second)).to eq([ "Not created yet", "Not in git", "Suspended", "Stopped", "Unknown", "Running", "Running" ])
    expect(page.css("tbody .c-status span").map { _1["class"] }).to eq(%w[warn warn warn fail warn ok ok].map { "dot-status dot-#{_1}" })
    expect(rows[3][3..4]).to eq([ "2 vCPU, 1.5 GB memory, 40 GB disk", "fleet-vm.example.net No IP while stopped" ])
    expect(rows[0][3..5]).to eq([ "—", "—", "Unknown" ])
    expect(page.at_css("tbody tr:last-child .inst-lock svg[aria-hidden='true']")).to be_present
    expect(page.text).to include("7 instances, 5 need attention", "Observed from vSphere by each root's last plan, 4 Dec 14:02 UTC.")
  end

  it "scopes the list to the chosen tenant, and says when its root is planning" do
    instance
    instance(tenant: "legacy/platform", name: "lb", address: "module.lb")
    Run.create!(job_type: "plan", parameters: { "root" => "legacy/platform" }, root: "legacy/platform", **Run.starter_columns(operator))
    get instances_path(tenant: "legacy/platform")
    expect(rows.map(&:first)).to eq([ "lb" ])
    expect(page.text).to include("1 instance in platform (Legacy) Legacy", "Planning platform (Legacy).")
    expect(page.at_css("caption").text).to eq("Instances, platform (Legacy)")
    expect(page.at_css("#instance_filters select[name=tenant] option[selected]")["value"]).to eq("legacy/platform")
    expect(page.at_css("main a[href='#{legacy_tenant_path('platform')}']").text).to eq("platform (Legacy)'s page")
  end

  it "refuses a tenant that doesn't exist instead of meaning every tenant, and follows plan ends live (R76-10)" do
    expect { post refresh_instances_path(tenant: "nope") }.not_to change(Run, :count)
    expect(response).to redirect_to(instances_path)
    expect(flash[:alert]).to eq("There is no tenant nope.")
    get instances_path
    expect(page.at_css("turbo-cable-stream-source")["signed-stream-name"]).to eq(Turbo::StreamsChannel.signed_stream_name(:instances))
  end

  it "says how to fill the list when there are no instances yet" do
    get instances_path
    expect(page.text).to include("Refresh starts a plan of each tenant's root")
    expect(page.css("form[action='#{refresh_instances_path}']")).to be_present
  end

  it "refreshes with a plan of each written tenant root not already planning, or of the chosen one" do
    new_tenant!("web") # its root isn't written: nothing to plan
    Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "running", **Run.starter_columns(operator))
    expect { post refresh_instances_path }.to change(Run, :count).by(3)
    expect(Run.where(state: "queued").pluck(:root)).to contain_exactly("legacy/homealert", "legacy/shadetree", "legacy/platform")
    expect(flash[:notice]).to eq("Planning homealert (Legacy), platform (Legacy), and shadetree (Legacy). This page reloads when each plan ends.")
    expect { post refresh_instances_path(tenant: "legacy/shadetree") }.not_to change(Run, :count)
    expect(flash[:notice]).to eq("Each root is already planning.")
    expect(response).to redirect_to(instances_path(tenant: "legacy/shadetree"))
    expect { post refresh_instances_path(tenant: "web") }.not_to change(Run, :count)
  end

  describe "drift (P1-DRIFT, mockup instance.html)" do
    let(:memory) { { "kind" => "outside", "resource" => "module.fleet.vsphere_virtual_machine.this", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } }
    let(:cpus) { { "kind" => "unapplied", "resource" => "module.fleet.vsphere_virtual_machine.this", "setting" => "CPUs", "from" => "2", "to" => "4" } }

    it "shows drift on the list as a Configuration chip, linking to its page" do
      drifted = instance(drift: [ memory ])
      instance(name: "calm", address: "module.calm")
      get instances_path
      expect(page.text).to include("2 instances, 1 needs attention")
      expect(rows.map { _1[2] }).to eq([ "Warning: Configuration: 1 difference", "None" ])
      expect(page.css("tbody a").pluck("href")).to include(instance_path(drifted), instance_path(drifted, tab: "overview"))
    end

    it "tells a hand change in vSphere apart from a merged change not applied yet, with the plan that saw them" do
      run = Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", **Run.starter_columns(operator))
      drifted = instance(drift: [ memory, cpus, { "kind" => "outside", "resource" => "module.fleet.cloudflare_record.this", "setting" => "Other settings", "names" => %w[comment tags] },
                                   { "kind" => "outside", "resource" => "module.fleet.cloudflare_record.www", "setting" => "Whole resource", "change" => "Deleted outside Terraform" } ],
                         last_plan_run: run, guest_id: "other5xLinux64Guest")
      get instance_path(drifted)
      expect(response).to have_http_status(:ok)
      tables = page.css("table").map { |t| t.css("tr").map { |tr| tr.css("th, td").map { _1.text.squish } } }
      expect(tables[0]).to eq([ [ "Setting", "In state (last apply)", "In vSphere now" ], [ "Memorymodule.fleet.vsphere_virtual_machine.this", "4 GB", "6 GB" ],
                                [ "Other settingsmodule.fleet.cloudflare_record.this", "comment, tags" ],
                                [ "Whole resourcemodule.fleet.cloudflare_record.www", "Deleted outside Terraform" ] ])
      expect(tables[1]).to eq([ [ "Setting", "In vSphere", "In git" ], [ "CPUsmodule.fleet.vsphere_virtual_machine.this", "2", "4" ] ])
      expect(page.text).to include("Drifted : 4 differences", "Changed in vSphere, outside Terraform", "In git, not applied yet",
                                   "Checked 4 Dec 14:02 UTC by plan ##{run.id}", "tf-config/projects/fleet/instance_fleet.tf",
                                   "vSphere guest ID", "other5xLinux64Guest")
      expect(page.css("dl div").map { _1.css("dt, dd").map(&:text).join(" ").squish }).to include("Size, as vSphere reports 2 vCPU, 4 GB, 40 GB")
      expect(page.at_css("a[href='#{run_path(run)}']")).to be_present
    end

    it "says when git, state and vSphere agree, or when one of them lacks the instance" do
      get instance_path(instance)
      expect(page.text).to include("In step : git, state and vSphere agree", "Refreshed every hour")
      expect(page.css("table").size).to eq(1)
      get instance_path(instance(name: "newbox", address: "module.newbox", in_state: false, power_state: nil, num_cpus: nil, ipv4: nil, dns_name: nil, os: nil))
      expect(page.text).to include("Not created yet : in git, not in vSphere")
      expect(page.css("dl div").map { _1.css("dt, dd").map(&:text).join(" ").squish }).to include("Size, as the plan declares Not known", "Address None yet", "Operating system Not known")
      get instance_path(instance(name: "orphan", address: "module.orphan[\"a\"]", in_git: false, protected: true))
      expect(page.text).to include("No longer in git : in vSphere, not in git", "A protected instance never is", "module.orphan[\"a\"]")
    end

    it "shows the image an instance was created from, how old it is, and whether it is the default (AC-3.3)" do
      build = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "succeeded", **Run.starter_columns(Audit::SYSTEM))
      image = Image.create!(family: "debian13", version: "debian13-2026-w46", state: "built", build_run: build, built_at: 3.weeks.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64,
                            ova_sha256: "c" * 64, ova_path: "/rails/storage/images/debian13-2026-w46/debian13-2026-w46.ova")
      image.promote!(actor: operator)
      get instance_path(instance(ovf_path: image.ova_path))
      expect(page.at_xpath("//th[text()='Image']/following-sibling::td").text.squish).to eq("debian13-2026-w46 built 21 days ago, the default")
      expect(page.at_css("a[href='#{image_path(image)}']")).to be_present
      get instance_path(instance(name: "handmade", address: "module.handmade", ovf_path: "/Users/me/debian.ova"))
      expect(page.at_xpath("//th[text()='Image']/following-sibling::td").text.squish).to eq("/Users/me/debian.ova not a console build")
      get instance_path(instance(name: "older", address: "module.older"))
      expect(page.at_xpath("//th[text()='Image']/following-sibling::td").text.squish).to start_with("None recorded")
    end

    it "refreshes the instance's project from its page and comes back to it, and hides removed instances" do
      shown = instance
      Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", **Run.starter_columns(operator))
      get instance_path(shown)
      expect(page.text).to include("planning now")
      expect(page.at_css("turbo-cable-stream-source")).to be_present
      Run.update_all(state: "succeeded")
      expect { post refresh_instances_path(tenant: "legacy/fleet", instance_id: shown.id) }.to change(Run, :count).by(1)
      expect(response).to redirect_to(instance_path(shown))
      get instance_path(instance(name: "gone", address: "module.gone", removed_at: Time.current))
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "agent (P1-AGENTS, FR-1.3, mockup instances.html and instance.html)" do
    around do |example|
      settings = Rails.configuration.x.console
      saved = settings[:fleet_cmdb_dashboard_url]
      settings[:fleet_cmdb_dashboard_url] = "https://fleet.example.net/"
      example.run
    ensure
      settings[:fleet_cmdb_dashboard_url] = saved
    end

    def agent!(name, **attributes)
      instance(name:, address: "module.#{name}", **attributes).tap do
        InstanceService.create!(tenant: "legacy/fleet", name:, state: "generated", services: { "fleet_agent" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
      end
    end

    # FLEET-AGENT-SERVICE: whether its services file lists the agent, and how fleet-cmdb last had the host.
    it "says on the list whether each instance has the agent and how fleet-cmdb has it, linking to its host by hostname" do
      agent!("fleet", fleet_host_id: 7, fleet_liveness: "online", fleet_read_at: 1.hour.ago)
      agent!("stale", fleet_host_id: 8, fleet_liveness: "offline", fleet_read_at: 1.hour.ago)
      agent!("tardy", fleet_host_id: 9, fleet_liveness: "stale", fleet_read_at: 1.hour.ago)
      agent!("unread")
      instance(name: "bare", address: "module.bare")
      get instances_path
      expect(rows.map { _1[6] }).to eq([ "Offline Open in fleet-cmdb ↗ (opens in a new tab)", "Stale Open in fleet-cmdb ↗ (opens in a new tab)", "Not installed",
                                         "Online Open in fleet-cmdb ↗ (opens in a new tab)", "Installed Open in fleet-cmdb ↗ (opens in a new tab)" ])
      expect(rows[0][2]).to include("Services: Agent offline") # a failure on the Services signal, so it sorts first
      expect(rows[1][2]).to include("Services: Agent stale") # then a warning
      expect(page.css("td.c-agent .dot-status").map { _1["class"].split.last }).to eq(%w[dot-fail dot-warn dot-off dot-ok dot-off])
      link = page.at_css("tbody a[href^='https://fleet.example.net/?']")
      expect(link.attributes.transform_values(&:value)).to include("href" => "https://fleet.example.net/?q=stale", "rel" => "noopener noreferrer")
      expect(link.at_css("span[aria-hidden='true']").text).to eq("↗")
      expect(link.at_css("span.sr-only").text).to eq(" (opens in a new tab)")
    end

    it "shows an instance with the agent with its host, and one without it where to add it, never install commands" do
      get instance_path(agent!("stg-shadetree", fleet_host_id: 7, fleet_liveness: "online", fleet_read_at: 1.hour.ago))
      expect(page.at_css("#agent_heading").parent.text.squish).to include("Online in fleet-cmdb", "Installed by Ansible as a service. Read from fleet-cmdb about 1 hour ago.")
      expect(page.at_css("a[href='https://fleet.example.net/?q=stg-shadetree']").text).to eq("Find stg-shadetree in fleet-cmdb ↗ (opens in a new tab)")
      get instance_path(agent!("pending", fleet_host_id: 8))
      expect(page.at_css("#agent_heading").parent.text.squish).to include("Not read from fleet-cmdb yet")
      get instance_path(instance(name: "bare", address: "module.bare"))
      expect(page.at_css("#agent_heading").parent.text.squish).to include("Not installed", "Add it from the Services tab")
      expect(page.text).not_to match(/curl|install\.sh|--token/)
    end

    it "shows no fleet-cmdb links until the dashboard's address is set" do
      Rails.configuration.x.console[:fleet_cmdb_dashboard_url] = nil
      shown = agent!("fleet")
      get instances_path
      expect(rows.first[6]).to eq("Installed")
      expect(page.css("tbody a[target='_blank']")).to be_empty
      get instance_path(shown)
      expect(page.css("a[target='_blank']")).to be_empty
    end
  end
end
