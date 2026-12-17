require "rails_helper"

# Request a VM (P2-REQUEST, FR-2.2, AC-2.1; mockup request.html).
RSpec.describe "Request a VM", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let(:token) { "fleet_prereg_#{'t' * 40}" }
  let(:image) { { label: "debian13-2026-w47", ovf_path: "/rails/storage/images/debian13-2026-w47.ova" } }
  let!(:small) { InstanceType.create!(name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 40) }

  def page = Nokogiri::HTML(response.body)

  def ask(check: false, **values)
    form = { tenant: "fleet", name: "stg-fleet", size: small.id.to_s, fleet_agent: "0" }.merge(values)
    post vm_request_path, params: { vm_request: form, check: (check ? "1" : nil) }.compact
  end

  before do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return(image)
    allow(VmRequest::Dns).to receive(:taken).and_return(nil)
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    # A VM is made only in a ready new tenant whose root is written (ADR 0021, ADR 0023 point 4).
    new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true)
    new_tenant!("shadetree", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "ready", interface_identifier: "opt10", root_written: true)
    cloudflare_checked!("example.net") # one zone: chosen for the operator (VM-DNS-ZONE)
  end

  it "shows the form from Instances, with the catalog, the default image, and the agent with nothing to paste" do
    get instances_path
    expect(page.at_css("a[href='#{new_vm_request_path}']").text).to include("Request VM")
    get new_vm_request_path(tenant: "shadetree")
    expect(response.headers["Cache-Control"]).to include("no-store")
    # From a tenant's page (or a list filtered to it), the tenant is fixed: no select, a link to choose another.
    expect(page.at_css("select#vm_request_tenant")).to be_nil
    expect(page.at_css("#vm_request_tenant_fixed").text).to eq("shadetree")
    expect(page.at_css("input[type=hidden][name='vm_request[tenant]']")["value"]).to eq("shadetree")
    expect(page.at_css("input[type=hidden][name=fixed]")["value"]).to eq("1")
    expect(page.at_css("a[href='#{new_vm_request_path}']").text).to eq("Choose another tenant")
    expect(page.css("input[name='vm_request[size]']").pluck("value")).to eq([ small.id.to_s, "custom" ])
    expect(page.text).to include("debian13-2026-w47 (default)", "pre-registers the host in fleet-cmdb through its operator API", "Pick a size, then Check.")
    expect(page.css("input[type=password]")).to be_empty
    expect(page.at_css("#vm_request_fleet_agent")["aria-describedby"]).to eq("fleet_agent_hint")
  end

  it "keeps a fixed tenant fixed on Check while it can take a VM, and brings the select back once it can't (PROJECT-PAGES)" do
    post vm_request_path, params: { vm_request: { tenant: "fleet", name: "stg-fleet", size: small.id.to_s, fleet_agent: "0" }, check: "1", fixed: "1" }
    expect(page.at_css("#vm_request_tenant_fixed").text).to eq("fleet")
    expect(page.text).to include("tf-config/tenants/fleet/instance_stg-fleet.tf")
    Tenant.find_by!(key: "fleet").update!(state: "deleting")
    post vm_request_path, params: { vm_request: { tenant: "fleet", name: "stg-fleet", size: small.id.to_s, fleet_agent: "0" }, check: "1", fixed: "1" }
    expect(page.at_css("#vm_request_tenant_fixed")).to be_nil
    expect(page.at_css("select#vm_request_tenant")).to be_present
  end

  it "opens one pull request's change with one generated file, without the agent (AC-2.1)" do
    ask
    change = ChangeRequest.sole
    expect(response).to redirect_to(change_request_path(change))
    expect(change).to have_attributes(root: "fleet", title: "Request stg-fleet in fleet", state: "proposing", token_box: nil)
    expect(change.paths).to eq([ "tf-config/tenants/fleet/instance_stg-fleet.tf" ])
    file = change.file_operations.sole.last
    expect(file.content).to include('ovf_path    = "/rails/storage/images/debian13-2026-w47.ova"', "guestinfo   = module.stg-fleet_cloud_init.guestinfo",
                                    "fleet_agent = false", "fleet_token         = null")
    expect(file.content).not_to include("variable ")
    expect(file.content).to include(%(dns_zone    = "example.net"))
    expect(change.files.first.dig("write", "dns_zone")).to eq("example.net")
    expect(change.files.first.dig("write", "disk_label")).to eq("disk0") # created from the image (VM-ONE-SHAPE)
    expect(Run.sole).to have_attributes(job_type: "propose", parameters: { "root" => "fleet", "change_request" => change.id })
  end

  # TENANT-CREATE: a VM requested into a new tenant goes in that tenant's own root, whose providers.tf looks its port
  # group up in the tenants file by the tenant's name, the key the tenants file has it under; and no legacy root looks
  # one up any more (the hand edit, ADR 0023 point 1), so a new fleet never hands its port group to tf-config/projects/fleet.
  # A stand-in for the plan evaluates the expression with the tenants file.
  it "puts a new tenant's VM on its port group, looked up by its own root under the name the tenants file uses, and no legacy root's" do
    file = Generated::InstanceFile.new(tenant: "fleet", name: "ci", network: "tenant", num_cpus: 1, memory_mb: 2048, disk_gb: 40, guest_id: "debian11_64Guest", dns_zone: "example.net")
    expect(file.path).to eq("tf-config/tenants/fleet/instance_ci.tf")
    expect(file.body).to include("network_id  = module.placement.tenant_network_id")
    providers = Generated::TenantRoot::File.new(tenant: "fleet", file: "providers.tf", bucket: "tf-state-example").body
    expression = providers[/^\s*tenant_port_group\s*=\s*(.+)$/, 1]
    entry = Generated::TenantsFile.for([ Tenant.find_by!(key: "fleet") ]).entries.sole
    expect(expression).to eq(%(try(var.tenants[#{entry[:tenant].to_json}].interface, null) == null ? null : var.tenants[#{entry[:tenant].to_json}].name))
    expect(Generated::TenantsFile.for([ Tenant.find_by!(key: "fleet") ]).body).to include(%(  "fleet" = {\n    name      = "t_fleet"))
    port_group = entry[:interface].nil? ? nil : entry[:name] # the expression, as Terraform evaluates it
    expect(port_group).to eq("t_fleet")
    placement = Rails.root.join("../tf-config/modules/placement/main.tf").read
    expect(placement).to include("name          = var.tenant_port_group", "value       = one(data.vsphere_network.tenant[*].id)")
    # The legacy roots still on main, whichever those are: the owner deletes them through the console (LEGACY-TENANT-DELETE).
    roots = Tenant::LEGACY_NAMES.map { Rails.root.join("../tf-config/projects", _1) }.select(&:directory?)
    roots.each do |root|
      expect(root.join("providers.tf").read).not_to include("tenant_port_group", "var.tenants")
      expect(root.join("variables.tf").read).not_to include(%(variable "tenants"))
      expect(root.glob("*.tf").map(&:read).join).not_to include("tenant_network_id") # no legacy VM is on a tenant's port group
    end
  end

  describe "the DNS zone (VM-DNS-ZONE, mockup tenant-request.html)" do
    def zone_options = page.css("select#vm_request_dns_zone option").map { [ _1["value"], _1.text, _1["selected"].present? ] }

    it "chooses the one zone Cloudflare's last check reached, and shows the name the VM will have" do
      get new_vm_request_path(tenant: "fleet")
      expect(zone_options).to eq([ [ "example.net", "example.net", true ] ])
      expect(page.at_css("#vm_request_dns_zone_hint").text).to include("The zones the Cloudflare token reached at its last check (", "a resize or a move keeps it")
      expect(page.at_css("#vm_request_dns_preview").text).to eq("<name>-vm.example.net")
      # It follows the name and zone as they change (dns_preview_controller.js), and the server renders the same text.
      expect(page.at_css("form[action='#{vm_request_path}']")["data-controller"]).to eq("tenant-choice dns-preview")
      expect([ page.at_css("#vm_request_name"), page.at_css("#vm_request_dns_zone") ].map { [ _1["data-dns-preview-target"], _1["data-action"] ] })
        .to eq([ %w[name dns-preview#update], %w[zone dns-preview#update] ])
      expect(page.at_css("#vm_request_dns_preview")["data-dns-preview-target"]).to eq("preview")
      ask(check: true)
      expect(page.at_css("#vm_request_dns_preview").text).to eq("stg-fleet-vm.example.net")
    end

    it "chooses none of several, refuses a request without one or with one the check didn't reach, and writes the one chosen" do
      cloudflare_checked!("example.net", "getshadetree.com")
      get new_vm_request_path(tenant: "fleet")
      expect(zone_options).to eq([ [ "", "Choose a DNS zone", false ], [ "example.net", "example.net", false ], [ "getshadetree.com", "getshadetree.com", false ] ])
      expect(page.at_css("#vm_request_dns_preview").text).to eq("<name>-vm.<zone>")
      ask
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#vm_request_dns_zone_error").text).to eq("Choose a DNS zone")
      expect(page.at_css("#vm_request_dns_zone")["aria-invalid"]).to eq("true")
      ask(dns_zone: "elsewhere.org")
      expect(page.at_css("#vm_request_dns_zone_error").text).to eq("elsewhere.org isn't a zone the Cloudflare token reached at its last check: choose another")
      expect(ChangeRequest.count).to eq(0)
      ask(dns_zone: "getshadetree.com")
      expect(ChangeRequest.sole.file_operations.sole.last.body).to include(%(dns_zone    = "getshadetree.com"))
    end

    it "refuses the form, with a link to the integration, until Cloudflare passes a check" do
      integration = Integration.for("cloudflare")
      integration.update_columns(last_check_state: nil, check_results: [])
      get new_vm_request_path(tenant: "fleet")
      expect(page.at_css("select#vm_request_dns_zone")).to be_nil
      expect(page.at_css("#vm_request_dns_zone_error").text).to include("Cloudflare isn't checked yet: run its connection test in Settings, Integrations.")
      expect(page.at_css("#vm_request_dns_zone_error a")["href"]).to eq(edit_integration_path("cloudflare"))
      expect(page.at_css("button.btn[type=submit]")["disabled"]).to be_present
      ask
      expect(response).to have_http_status(:unprocessable_content)
      expect(ChangeRequest.count).to eq(0)

      integration.update_columns(last_check_state: "failed", last_checked_at: Time.current)
      get new_vm_request_path(tenant: "fleet")
      expect(page.at_css("#vm_request_dns_zone_error").text).to include("Cloudflare's last connection test failed")
      # A token saved after the last passing check isn't the one it checked.
      cloudflare_checked!("example.net").update_columns(last_checked_at: 1.day.ago)
      get new_vm_request_path(tenant: "fleet")
      expect(page.at_css("select#vm_request_dns_zone")).to be_nil
    end
  end

  it "makes the VM in a new tenant's own root, offering only new tenants that can take one, and says why the others can't (ADR 0023 point 4)" do
    new_tenant!("homealert", posture: "private", vlan_id: 2901, subnet: "10.29.192.0/28", state: "creating")
    new_tenant!("web", posture: "public", vlan_id: 2802, subnet: "10.28.192.16/28", state: "ready", interface_identifier: "opt11") # root not written yet
    get new_vm_request_path
    expect(page.at_css("select#vm_request_network")).to be_nil # no network to choose
    options = page.css("select#vm_request_tenant option").to_h { [ _1["value"], [ _1.text, _1["disabled"].present? ] ] }
    expect(options).to eq("fleet" => [ "fleet", false ], "homealert" => [ "homealert (creating)", true ], "shadetree" => [ "shadetree", false ],
                          "web" => [ "web (root not written yet)", true ]) # never a legacy tenant
    expect(page.at_css("select#vm_request_tenant option[selected]").text).to eq("fleet") # the first that can take a VM
    expect(page.at_css("button.btn[type=submit]")["disabled"]).to be_nil
    expect(page.at_css("#vm_request_tenant_hint").text).to include("written into the tenant's own root", "Legacy tenants take no new VMs")

    get new_vm_request_path(tenant: "legacy/platform") # by its address, for a tenant that can't take one: says why at once, chosen for nobody
    expect(page.at_css("#vm_request_tenant_error").text).to include("Tenant platform (Legacy) is a legacy tenant: it takes no new VMs. Request the VM in a new tenant.")
    expect(page.at_css(".notice-alert a")["href"]).to eq(legacy_tenant_path("platform"))
    expect(page.at_css("select#vm_request_tenant option[selected]")).to be_nil # the browser shows the first: the blank one
    expect(page.at_css("select#vm_request_tenant option").then { [ _1["value"], _1.text ] }).to eq([ "", "Choose a tenant" ])
    expect(page.at_css("button.btn[type=submit]")["disabled"]).to be_present # until a tenant that can take a VM is chosen
    expect(page.css("[id$=_error]").map { _1["id"] }).to eq([ "vm_request_tenant_error" ]) # nothing else yet
    ask(tenant: "homealert", name: "ci")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#vm_request_tenant_error").text).to include("Tenant homealert isn't ready yet (creating): request the VM once it is.")
    ask(tenant: "web", name: "ci")
    expect(page.at_css("#vm_request_tenant_error").text).to eq("Tenant web has no VM root yet: Write its root, on its page, first.")
    ask(tenant: "legacy/fleet", name: "ci")
    expect(page.at_css("#vm_request_tenant_error").text).to include("Tenant fleet (Legacy) is a legacy tenant")
    ask(tenant: "../fleet", name: "ci")
    expect(page.at_css("#vm_request_tenant_error").text).to include("Tenant isn't a tenant")
    expect(ChangeRequest.count).to eq(0)

    ask(name: "ci")
    change = ChangeRequest.sole
    expect(change.files.first.dig("write", "network")).to eq("tenant")
    expect(change.file_operations.sole.last.content).to include("network_id  = module.placement.tenant_network_id")
  end

  it "refuses a request once the tenant's /28 is full, counting VMs on their way" do
    allow_any_instance_of(Tenant).to receive(:vm_count).and_return(13)
    get new_vm_request_path
    expect(page.at_css("select#vm_request_tenant option[value=fleet]").text).to eq("fleet (full)")
    ask
    expect(page.at_css("#vm_request_tenant_error").text).to include("Tenant fleet is full: its /28 has room for 13 VMs.")
    expect(ChangeRequest.count).to eq(0)
  end

  it "pre-registers the host through fleet-cmdb with the agent, which needs the integration set up (FR-2.2, ADR 0015)" do
    ask(fleet_agent: "1")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#vm_request_fleet_agent_error").text).to include("needs fleet-cmdb set up in Settings, Integrations")
    expect(page.at_css("#vm_request_fleet_agent")["aria-invalid"]).to eq("true")
    expect(ChangeRequest.count).to eq(0)

    Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }
    ask(fleet_agent: "1")
    expect(page.at_css("#vm_request_fleet_agent_error").text).to include("fleet_cmdb_dashboard_url in config/console.yml") # the public-name guard needs it (R107-N3)
    allow(Rails.configuration.x.console).to receive(:[]).with(:fleet_cmdb_dashboard_url).and_return("https://fleet.example.com")
    ask(fleet_agent: "1", check: true)
    expect(page.text).to include("Pre-register stg-fleet in fleet-cmdb")
    ask(fleet_agent: "1", fleet_token: token) # a pasted token is no longer a field: ignored, never kept
    change = ChangeRequest.sole
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to eq("Requested stg-fleet. The worker is pre-registering it in fleet-cmdb, then opening the pull request and planning it.")
    expect(change).to have_attributes(state: "proposing", token_box: nil, fleet_state: "registering", token_variable: "fleet_token_stg_fleet")
    expect(Run.sole).to have_attributes(job_type: "fleet_preregister", parameters: { "tenant" => "fleet", "change_request" => change.id })
    expect(change.fleet_run).to eq(Run.sole)
    content = change.file_operations.sole.last.content
    expect(content).to include("fleet_token         = var.fleet_token_stg_fleet", "sensitive   = true", "fleet_agent = true")
  end

  it "checks the name: a hostname, not reserved, not a VM or a request in any tenant, saying where, not in DNS (ADR 0023 point 8)" do
    taken = Instance.create!(tenant: "legacy/shadetree", name: "taken", address: "module.taken", in_git: true, in_state: true)
    Instance.create!(tenant: "legacy/shadetree", name: "gone", address: "module.gone", in_git: true, removed_at: 1.day.ago)
    ask(name: "other")
    other = ChangeRequest.sole
    allow(VmRequest::Dns).to receive(:taken).with("resolves").and_return("resolves-vm.example.net")
    {
      "-x" => "must be 2 to 63", "a" => "must be 2 to 63", "placement" => "is reserved", "taken" => "taken is already a VM in tenant shadetree (Legacy): open taken.",
      "other" => "other is already requested in tenant fleet (change ##{other.id}): open change ##{other.id}.", "resolves" => "already resolves in DNS (resolves-vm.example.net)"
    }.each do |name, message|
      ask(name:)
      expect(page.at_css("#vm_request_name_error").text).to include(message), name
      expect(page.at_css("#vm_request_name")["aria-invalid"]).to eq("true")
    end
    ask(name: "taken")
    expect(page.at_css("#vm_request_name_error a")["href"]).to eq(instance_path(taken))
    ask(name: "other")
    expect(page.at_css("#vm_request_name_error a")["href"]).to eq(change_request_path(other))
    ask(name: "gone") # a retired VM's name is free again
    expect(ChangeRequest.count).to eq(2)
  end

  it "takes a custom size or a bigger disk, and refuses sizes it doesn't know" do
    ask(size: "custom", vcpus: "2", memory_gb: "3", disk_gb: "60")
    expect(ChangeRequest.last.file_operations.sole.last.body).to include("num_cpus    = 2", "memory      = 3072", "disk_gb     = 60")
    ask(name: "bigger", disk_gb: "80")
    expect(ChangeRequest.last.file_operations.sole.last.body).to include("num_cpus    = 1", "disk_gb     = 80")
    ask(name: "x1", size: "")
    expect(page.text).to include("Size is required")
    ask(name: "x1", size: "999999")
    expect(page.text).to include("Size isn't in the catalog")
    ask(name: "x1", size: "custom", vcpus: "0", memory_gb: "", disk_gb: "1.5")
    expect(page.text).to include("vCPU must be a whole number from 1 to 256", "Memory must be a whole number from 1 to 4,096", "Disk must be a whole number")
  end

  it "shows the capacity check, refuses over capacity with the numbers, and needs a yes past 80% (FR-2.1)" do
    ask(check: true)
    expect(response).to have_http_status(:ok)
    expect(page.text).to include("Fits", "vCPU 1 of 16, memory 2 of 32 GB, disk 40 of 500 GB")
    expect(ChangeRequest.count).to eq(0)
    ask(size: "custom", vcpus: "2", memory_gb: "40", disk_gb: "40")
    expect(page.text).to include("Doesn't fit", "Memory would need 40 GB: 0 reserved + 40 requested, over the host's 32 GB by 8 GB.")
    ask(size: "custom", vcpus: "2", memory_gb: "27", disk_gb: "40")
    expect(page.text).to include("Fits, past 80%", "Going ahead past 80% is needed")
    expect(ChangeRequest.count).to eq(0)
    ask(size: "custom", vcpus: "2", memory_gb: "27", disk_gb: "40", accept_warning: "1")
    expect(ChangeRequest.count).to eq(1)
    HostCapacity.delete_all
    ask(name: "later")
    expect(page.text).to include("Requests are refused until the host's totals are set")
  end

  it "refuses every request until a default image is set" do
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return(nil)
    ask
    expect(page.text).to include("No default image is set")
    get new_vm_request_path
    expect(page.text).to include("Image: none set")
  end

  it "backs the name with the database: two current instances of one name in any tenants are refused (ADR 0023 point 8)" do
    Instance.create!(tenant: "legacy/fleet", name: "racing", address: "module.racing")
    expect { Instance.insert!({ tenant: "fleet", name: "racing", address: "module.racing" }) }.to raise_error(ActiveRecord::RecordNotUnique, /index_instances_current_name/)
  end

  it "checks again under a lock, so two requests at once can't both take a name (review R89-6)" do
    form = VmRequest.new(tenant: "fleet", name: "racing", size: small.id.to_s)
    allow(form).to receive(:valid?).and_return(true, false) # another request took it in between
    expect(form.submit!(actor: operator)).to be_nil
    expect(ChangeRequest.count).to eq(0)
  end
end
