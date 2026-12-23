require "rails_helper"

# Request a VM (P2-REQUEST, FR-2.2, AC-2.1; mockup request.html).
RSpec.describe "Request a VM", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let(:token) { "fleet_prereg_#{'t' * 40}" }
  let(:image) { { label: "debian13-2026-w47", ovf_path: "/rails/storage/images/debian13-2026-w47.ova" } }
  let!(:small) { InstanceType.create!(name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 40) }

  def page = Nokogiri::HTML(response.body)

  def ask(check: false, **values)
    form = { tenant: "fleet", name: "stg-fleet", size: small.id.to_s }.merge(values)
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

  it "shows the form from Instances, with the catalog, the default image, and nothing to paste for the agent" do
    get instances_path
    expect(page.at_css("a[href='#{new_vm_request_path}']").text).to include("Request instance")
    get new_vm_request_path(tenant: "shadetree")
    expect(response.headers["Cache-Control"]).to include("no-store")
    # From a tenant's page (or a list filtered to it), the tenant is fixed: no select, a link to choose another.
    expect(page.at_css("select#vm_request_tenant")).to be_nil
    expect(page.at_css("#vm_request_tenant_fixed").text).to eq("shadetree")
    expect(page.at_css("input[type=hidden][name='vm_request[tenant]']")["value"]).to eq("shadetree")
    expect(page.at_css("input[type=hidden][name=fixed]")["value"]).to eq("1")
    expect(page.at_css("a[href='#{new_vm_request_path}']").text).to eq("Choose another tenant")
    expect(page.css("input[name='vm_request[size]']").pluck("value")).to eq([ small.id.to_s, "custom" ])
    expect(page.text).to include("debian13-2026-w47 (default)", "the worker pre-registers the host in fleet-cmdb then", "Pick a size, then Check.")
    expect(page.css("input[type=password]")).to be_empty
  end

  it "keeps a fixed tenant fixed on Check while it can take a VM, and brings the select back once it can't (PROJECT-PAGES)" do
    post vm_request_path, params: { vm_request: { tenant: "fleet", name: "stg-fleet", size: small.id.to_s }, check: "1", fixed: "1" }
    expect(page.at_css("#vm_request_tenant_fixed").text).to eq("fleet")
    Tenant.find_by!(key: "fleet").update!(state: "deleting")
    post vm_request_path, params: { vm_request: { tenant: "fleet", name: "stg-fleet", size: small.id.to_s }, check: "1", fixed: "1" }
    expect(page.at_css("#vm_request_tenant_fixed")).to be_nil
    expect(page.at_css("select#vm_request_tenant")).to be_present
  end

  it "opens one pull request's change with one generated file, without the agent (AC-2.1)" do
    ask
    change = ChangeRequest.sole
    expect(response).to redirect_to(change_request_path(change))
    expect(change).to have_attributes(root: "fleet", title: "Request stg-fleet in fleet", state: "proposing", fleet_state: nil)
    expect(change.paths).to eq([ "tf-config/tenants/fleet/instance_stg-fleet.tf" ])
    file = change.file_operations.sole.last
    expect(file.content).to include('ovf_path         = "/rails/storage/images/debian13-2026-w47.ova"', "guestinfo        = module.stg-fleet_cloud_init.guestinfo",
                                      "enable_disk_uuid = true\n  mac_address      = \"00:50:56:00:00:01\"\n}")
    expect(file.content).not_to include("variable ", "fleet_agent", "fleet_token") # the agent is a service (FLEET-AGENT-SERVICE)
    expect(file.content).to include(%(dns_zone         = "example.net"))
    expect(change.files.first.dig("write", "dns_zone")).to eq("example.net")
    expect(change.files.first.dig("write", "disk_label")).to eq("disk0") # created from the image (VM-ONE-SHAPE)
    expect(change.files.first.dig("write", "disk_uuid")).to be(true) # disk.EnableUUID from the start (VOLUME-DISKS)
    # A static MAC address of its own, which every rebuild keeps (VOLUME-REBUILD; owner, 2026-12-21).
    expect(MacAddress.sole).to have_attributes(address: "00:50:56:00:00:01", tenant: "fleet", instance_name: "stg-fleet")
    expect(change.files.first.dig("write", "mac_address")).to eq("00:50:56:00:00:01")
    expect(Run.sole).to have_attributes(job_type: "propose", parameters: { "root" => "fleet", "change_request" => change.id })
  end

  # TENANT-CREATE: a VM requested into a new tenant goes in that tenant's own root, whose providers.tf looks its port
  # group up in the tenants file by the tenant's name, the key the tenants file has it under; and no legacy root looks
  # one up any more (the hand edit, ADR 0023 point 1), so a new fleet never hands its port group to tf-config/projects/fleet.
  # A stand-in for the plan evaluates the expression with the tenants file.
  it "puts a new tenant's VM on its port group, looked up by its own root under the name the tenants file uses, and no legacy root's" do
    file = Generated::InstanceFile.new(tenant: "fleet", name: "ci", network: "tenant", num_cpus: 1, memory_mb: 2048, disk_gb: 40, guest_id: "debian11_64Guest", dns_zone: "example.net")
    expect(file.path).to eq("tf-config/tenants/fleet/instance_ci.tf")
    expect(file.body).to include("network_id = module.placement.tenant_network_id")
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
      expect(ChangeRequest.sole.file_operations.sole.last.body).to include(%(dns_zone         = "getshadetree.com"))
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
    expect(page.at_css("#vm_request_tenant_hint").text).to include("written into the tenant's own root", "Legacy tenants take no new instances")

    get new_vm_request_path(tenant: "legacy/platform") # by its address, for a tenant that can't take one: says why at once, chosen for nobody
    expect(page.at_css("#vm_request_tenant_error").text).to include("Tenant platform (Legacy) is a legacy tenant: it takes no new instances. Request the instance in a new tenant.")
    expect(page.at_css(".notice-alert a")["href"]).to eq(legacy_tenant_path("platform"))
    expect(page.at_css("select#vm_request_tenant option[selected]")).to be_nil # the browser shows the first: the blank one
    expect(page.at_css("select#vm_request_tenant option").then { [ _1["value"], _1.text ] }).to eq([ "", "Choose a tenant" ])
    expect(page.at_css("button.btn[type=submit]")["disabled"]).to be_present # until a tenant that can take a VM is chosen
    expect(page.css("[id$=_error]").map { _1["id"] }).to eq([ "vm_request_tenant_error" ]) # nothing else yet
    ask(tenant: "homealert", name: "ci")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#vm_request_tenant_error").text).to include("Tenant homealert isn't ready yet (creating): request the instance once it is.")
    ask(tenant: "web", name: "ci")
    expect(page.at_css("#vm_request_tenant_error").text).to eq("Tenant web has no instance root yet: Write its root, on its page, first.")
    ask(tenant: "legacy/fleet", name: "ci")
    expect(page.at_css("#vm_request_tenant_error").text).to include("Tenant fleet (Legacy) is a legacy tenant")
    ask(tenant: "../fleet", name: "ci")
    expect(page.at_css("#vm_request_tenant_error").text).to include("Tenant isn't a tenant")
    expect(ChangeRequest.count).to eq(0)

    ask(name: "ci")
    change = ChangeRequest.sole
    expect(change.files.first.dig("write", "network")).to eq("tenant")
    expect(change.file_operations.sole.last.content).to include("network_id       = module.placement.tenant_network_id")
  end

  it "refuses a request once the tenant's /28 is full, counting VMs on their way" do
    allow_any_instance_of(Tenant).to receive(:vm_count).and_return(13)
    get new_vm_request_path
    expect(page.at_css("select#vm_request_tenant option[value=fleet]").text).to eq("fleet (full)")
    ask
    expect(page.at_css("#vm_request_tenant_error").text).to include("Tenant fleet is full: its /28 has room for 13 instances.")
    expect(ChangeRequest.count).to eq(0)
  end

  it "checks the name: a hostname, not reserved, not a VM or a request in any tenant, saying where, not in DNS (ADR 0023 point 8)" do
    taken = Instance.create!(tenant: "legacy/shadetree", name: "taken", address: "module.taken", in_git: true, in_state: true)
    Instance.create!(tenant: "legacy/shadetree", name: "gone", address: "module.gone", in_git: true, removed_at: 1.day.ago)
    ask(name: "other")
    other = ChangeRequest.sole
    allow(VmRequest::Dns).to receive(:taken).with("resolves").and_return("resolves-vm.example.net")
    # A retired instance's kept volumes, in any root: the datastore's volumes/kept/ is theirs (VOLUME-DISKS).
    Volume.create!(tenant: "legacy/shadetree", address: "vsphere_virtual_disk.kept_data", path: "volumes/kept/data.vmdk", name: "data", volumes_file: "kept", observed_at: Time.current)
    {
      "kept" => "kept's volumes are still kept in tenant shadetree (Legacy) (volumes_kept.tf): attach them all in step 3, delete them, or choose another name",
      "-x" => "must be 2 to 63", "a" => "must be 2 to 63", "placement" => "is reserved", "taken" => "taken is already an instance in tenant shadetree (Legacy): open taken.",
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
    expect(ChangeRequest.last.file_operations.sole.last.body).to include("num_cpus         = 2", "memory           = 3072", "disk_gb          = 60")
    ask(name: "bigger", disk_gb: "80")
    expect(ChangeRequest.last.file_operations.sole.last.body).to include("num_cpus         = 1", "disk_gb          = 80")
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

  # The Services step (SERVICES-MARKETPLACE; mockup services-v3-request.html): any catalog service, what it needs added
  # and locked, written to the VM's services file in the same change and installed once the apply creates it.
  describe "the Services step" do
    let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
    let(:postgres) { { app_user: "stg_fleet", app_databases: "stg_fleet_production, stg_fleet_production_cache", app_password: "STG_FLEET_DB" } }

    def services(selected, inputs = {}, backups = {}) = { selected: selected.index_with { "1" }, inputs:, backups: }

    def vm_access! = Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }

    def bucket! = Integration.transaction { Integration.for("backup_bucket").change!(settings: { bucket: "op-works-backups" }, secret: BackupBundle.credential, actor: operator) }

    it "offers no service before a plan has recorded the catalog, and refuses services then" do
      get new_vm_request_path(tenant: "fleet")
      expect(page.text).to include("Services Ansible installs can be chosen once a plan has recorded the catalog from main")
      expect(page.css(".pk b")).to be_empty
      ask(services: services(%w[docker]))
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#vm_request_services_error").text).to include("Services can be chosen once a plan has recorded the catalog from main")
      StoredCatalog.create!(commit_sha: "a" * 40, entries: { "docker" => "name: other\n" }, synced_at: Time.current) # recorded, but no longer checks
      get new_vm_request_path(tenant: "fleet")
      expect(page.css(".pk b")).to be_empty
    end

    it "shows the catalog's cards, PostgreSQL's inputs and backups, and adds and locks what a service needs" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      get new_vm_request_path(tenant: "fleet")
      # Not the GitHub runner (RUNNER-REGISTRATION-SCOPE): its target is chosen on the instance's Services tab.
      expect(page.css(".pk b").map(&:text)).to eq([ "Docker", "PostgreSQL", "Plausible", "Fleet agent" ])
      expect(page.css(".mk-cat").map { _1.text.squish }).to eq([ "All 4", "Runtime 1", "Databases 1", "Monitoring 1", "Agents 1" ])
      expect(page.at_css("#vm_request_inputs_postgres_app_user")["name"]).to eq("vm_request[services][inputs][postgres][app_user]")
      expect(page.at_css("#vm_request_backups_choice option[selected]")["value"]).to eq("pg_dump:weekly")
      expect(page.at_css("#vm_request_backups_at")["value"]).to eq("03:00")
      expect(page.text).not_to include("What will happen", "What happens")

      ask(check: true, services: services(%w[postgres], { postgres: }, { choice: "pg_dump:daily", at: "01:30" }))
      File.write(File.join(ENV["RUN_DUMPS"], "services-request.html"), response.body) if ENV["RUN_DUMPS"]
      docker = page.at_css("#vm_request_services_docker")
      expect([ docker["checked"], docker["disabled"] ]).to eq(%w[checked disabled])
      expect(page.at_css("[data-for=docker]").text.squish).to eq("Added: PostgreSQL needs it")
      expect(page.at_css("[data-for=postgres]").key?("hidden")).to be(true)
      expect(page.at_css("#vm_request_inputs_postgres_app_user")["value"]).to eq("stg_fleet")
      expect(page.at_css("#vm_request_backups_choice option[selected]")["value"]).to eq("pg_dump:daily")
      expect(page.at_css("#vm_request_services_error").text).to include("need Instance access to be installed")
    end

    it "writes the services file beside the VM's in one change, with PostgreSQL's backups, and says why it can't" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      vm_access!
      ask(services: services(%w[postgres], { postgres: }))
      expect(page.at_css("#vm_request_services_error").text).to include("backups need the Backup bucket")
      ask(services: services(%w[postgres], { postgres: }, { choice: "none" }))
      expect(page.at_css("#vm_request_services_error").text).to include("STG_FLEET_DB isn't set in Settings, Service secrets")
      ask(services: services(%w[postgres], { postgres: postgres.except(:app_user) }, { choice: "none" }))
      expect(page.at_css("#vm_request_services_error").text).to include("don't fit the catalog: postgres.app_user is required")

      ServiceSecret.put!(name: "STG_FLEET_DB", value: "the database password", actor: operator)
      bucket!
      ask(services: services(%w[postgres], { postgres: }, { choice: "pgbackrest", at: "04:00" }))
      change = ChangeRequest.sole
      expect(response).to redirect_to(change_request_path(change))
      expect(flash[:notice]).to end_with("Its services are installed once it is created.")
      expect(change.title).to eq("Request stg-fleet in fleet with docker, postgres, backup_agent")
      expect(change.paths).to eq([ "tf-config/tenants/fleet/instance_stg-fleet.tf", "tf-config/tenants/fleet/instance_stg-fleet.services.yml" ])
      expect(change.target_path).to eq("tf-config/tenants/fleet/instance_stg-fleet.tf")
      expect(change.services_file["services"]).to eq(
        "docker" => {}, "postgres" => { "app_user" => "stg_fleet", "app_databases" => %w[stg_fleet_production stg_fleet_production_cache], "app_password" => { "secret" => "STG_FLEET_DB" } },
        "backup_agent" => { "method" => "pgbackrest", "databases" => %w[stg_fleet_production], "at" => "04:00" }
      )
      expect(change.file_operations.last.last.content).to start_with("# Generated by the Homelab Cloud console")
    end

    it "takes a service alone, and malformed fields as nothing" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      vm_access!
      post vm_request_path, params: { vm_request: { tenant: "fleet", name: "stg-fleet", size: small.id.to_s, services: { selected: "x", inputs: "y", backups: "z" } } }
      expect(ChangeRequest.sole.paths.size).to eq(1)
      ChangeRequest.sole.destroy!
      ask(name: "stg-box", services: services(%w[docker github_runner nope], { github_runner: { target: "org:example-org", runners: "1", labels: "ci" } }))
      expect(ChangeRequest.sole.services_file["services"]).to eq("docker" => {}) # the runner is installed from the Services tab (RUNNER-REGISTRATION-SCOPE)
    end

    # FLEET-AGENT-SERVICE: picked at request, the agent is in the services file and installs with the others after the
    # apply; nothing is pre-registered and no token is held before then.
    it "writes the fleet agent to the services file like any service, once fleet-cmdb is set up" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      vm_access!
      get new_vm_request_path(tenant: "fleet")
      agent = page.at_css("#vm_request_services_fleet_agent")
      expect(agent["disabled"]).to be_nil
      expect(page.at_css("##{agent['aria-describedby']}").text).to eq("Needs outbound to raw.githubusercontent.com and fleet-cmdb's agent API from a protected or private tenant: add them on its Access tab first.")
      ask(services: services(%w[fleet_agent]))
      expect(page.at_css("#vm_request_services_error").text).to include("the fleet agent needs fleet-cmdb set up in Settings, Integrations")
      expect(ChangeRequest.count).to eq(0)

      Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan", dashboard_url: "https://fleet.example.com" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }
      stub_fleet_releases(tags: %w[0.1.1 0.2.0 0.3.0])
      ask(services: services(%w[fleet_agent]), fleet_token: "fleet_prereg_#{'t' * 40}") # a pasted token isn't a field: ignored, never kept
      change = ChangeRequest.sole
      expect(flash[:notice]).to eq("Creating stg-fleet. It needs your approval once it is ready. Its services are installed once it is created.")
      expect(change).to have_attributes(title: "Request stg-fleet in fleet with fleet_agent", fleet_state: nil, fleet_host_id: nil)
      expect(change.services_file["services"]).to eq("fleet_agent" => { "version" => "0.3.0" }) # the latest, by default (owner, 2026-12-17)
      expect(change.file_operations.first.last.content).not_to include("fleet_agent", "fleet_token")
      expect(Run.sole).to have_attributes(job_type: "propose")
    end

    # Owner, 2026-12-17: the Services step offers fleet-cmdb's releases as the install dialog does, the latest chosen.
    it "offers fleet-cmdb's releases on the fleet agent's card, the latest chosen, and refuses while they can't be read" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      vm_access!
      Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan", dashboard_url: "https://fleet.example.com" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }
      stub_fleet_releases(tags: %w[0.1.1 0.2.0 0.3.0])
      get new_vm_request_path(tenant: "fleet")
      select = page.at_css("select#vm_request_inputs_fleet_agent_version")
      expect(select["name"]).to eq("vm_request[services][inputs][fleet_agent][version]")
      expect(select.css("option").map(&:text)).to eq([ "0.3.0 (latest)", "0.2.0", "0.1.1" ])
      expect(select.at_css("option[selected]")["value"]).to eq("0.3.0")
      ask(name: "", services: services(%w[fleet_agent])) # refused for its name: the card stays ticked, the latest still chosen
      ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "request-services-step.html"), response.body)
      expect(page.at_css("#vm_request_services_fleet_agent")["checked"]).to be_present
      expect(page.at_css("select#vm_request_inputs_fleet_agent_version option[selected]")["value"]).to eq("0.3.0")
      ask(services: services(%w[fleet_agent], { fleet_agent: { version: "0.1.1" } }))
      expect(ChangeRequest.sole.services_file["services"]).to eq("fleet_agent" => { "version" => "0.1.1" })
      ChangeRequest.sole.destroy!
      ask(services: services(%w[fleet_agent], { fleet_agent: { version: "0.0.9" } }))
      expect(page.at_css("#vm_request_services_error").text).to include("fleet agent 0.0.9 isn't a release fleet-cmdb offers for this instance: choose one of 0.3.0, 0.2.0, 0.1.1")

      stub_request(:get, Integrations::FleetReleases::TAGS).to_timeout
      get new_vm_request_path(tenant: "fleet")
      expect(page.at_css("select#vm_request_inputs_fleet_agent_version")["disabled"]).to be_present
      expect(page.at_css("#vm_request_inputs_fleet_agent_version_hint").text).to start_with("No release to choose: Couldn't reach GitHub for hostilecity/fleet-security's release tags")
      ask(services: services(%w[fleet_agent]))
      expect(page.at_css("#vm_request_services_error").text).to include("fleet-cmdb's agent releases can't be read, so the release to install can't be chosen: Couldn't reach GitHub")
      expect(ChangeRequest.count).to eq(0)
    end

    it "doesn't offer the fleet agent where no release supports the family (ADR 0020)" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      vm_access!
      stub_const("VmRequest::FAMILY", "ubuntu2604")
      get new_vm_request_path(tenant: "fleet")
      expect(page.at_css("#vm_request_services_fleet_agent")["disabled"]).to eq("disabled")
      expect(page.at_css(".pk.gated").text.squish).to include("Not offered", "No agent release supports Ubuntu 26.04 LTS yet.")
      ask(services: services(%w[fleet_agent docker]))
      expect(ChangeRequest.sole.services_file["services"]).to eq("docker" => {}) # never chosen
    end
  end
end
