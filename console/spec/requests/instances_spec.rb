require "rails_helper"

# Instances (P1-IMPORT, FR-1.2; its Refresh and its page; the list is instances_list_spec.rb's).
RSpec.describe "Instances", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def instance(**attributes)
    Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, power_state: "on", num_cpus: 2,
                     memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.21", dns_name: "fleet-vm.example.net", os: "Debian 13",
                     observed_at: Time.utc(2026, 12, 4, 14, 2), **attributes)
  end

  it "refuses a tenant that doesn't exist instead of meaning every tenant, and follows plan ends live (R76-10)" do
    expect { post refresh_instances_path(tenant: "nope") }.not_to change(Run, :count)
    expect(response).to redirect_to(instances_path)
    expect(flash[:alert]).to eq("There is no tenant nope.")
    get instances_path
    expect(page.at_css("turbo-cable-stream-source")["signed-stream-name"]).to eq(Turbo::StreamsChannel.signed_stream_name(:instances))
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
    before { fleet_cmdb_dashboard!("https://fleet.example.net/") }

    def agent!(name, **attributes)
      instance(name:, address: "module.#{name}", **attributes).tap do
        InstanceService.create!(tenant: "legacy/fleet", name:, state: "generated", services: { "fleet_agent" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
      end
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

    it "shows no fleet-cmdb links until the integration's public dashboard address is saved" do
      fleet_cmdb_dashboard!(nil)
      shown = agent!("fleet")
      get instance_path(shown)
      expect(page.css("main a[target='_blank']")).to be_empty
    end
  end
end
