require "rails_helper"

# Request instance (P2-REQUEST, FR-2.2, AC-2.1; REQUEST-STEPS, mockups request-steps-*.html): what each step checks, and
# the change the request makes. How the steps keep what is typed is in vm_request_steps_spec.rb.
RSpec.describe "Request instance", :request_steps, :signed_in, type: :request do
  include ActiveJob::TestHelper

  let(:image) { { label: "debian13-2026-w47", ovf_path: "/rails/storage/images/debian13-2026-w47.ova" } }
  let!(:small) { InstanceType.create!(name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 40) }

  let(:defaults) { { tenant: "fleet", name: "stg-fleet", size: small.id.to_s } }

  def problem(id) = page.at_css("##{id}_error")&.text&.squish

  before do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return(image)
    vm_access!
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    # A VM is made only in a ready new tenant whose root is written (ADR 0021, ADR 0023 point 4).
    new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true)
    new_tenant!("shadetree", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "ready", interface_identifier: "opt10", root_written: true)
    cloudflare_checked!("example.net") # one zone: chosen for the operator (VM-DNS-ZONE)
  end

  it "opens from Instances, or from a tenant with the tenant fixed, at an address of its own that keeps nothing yet" do
    get instances_path
    expect(page.at_css("a[href='#{new_vm_request_path}']").text).to include("Request instance")
    get new_vm_request_path(tenant: "shadetree")
    expect(response.location).to match(%r{/instances/request/\h{8}-[\h-]{27}/instance\?tenant=shadetree\z})
    follow
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(page.at_css("select#vm_request_tenant")).to be_nil
    expect(page.at_css("#vm_request_tenant_fixed").text).to eq("shadetree")
    expect(page.at_css("input[type=hidden][name='vm_request[tenant]']")["value"]).to eq("shadetree")
    expect(page.at_css("button[name=free_tenant]").text).to eq("Change")
    expect(page.css("input[name='vm_request[size]']").pluck("value")).to eq([ small.id.to_s, "custom" ])
    expect(page.css("a.btn-outline").pluck("href")).to eq([ tenant_path("shadetree") ]) # Cancel
    expect(page.css("[id$=_error]")).to be_empty # nothing is checked before Continue
    expect(InstanceDraft.count).to eq(0)
  end

  it "brings the list back on a fixed tenant's Change, and once the tenant can't take an instance, keeping the rest (PROJECT-PAGES)" do
    press("instance", { **defaults, fixed: "1" }, button: { free_tenant: "1" })
    follow
    expect(page.at_css("#vm_request_tenant_fixed")).to be_nil
    expect(page.at_css("select#vm_request_tenant option[selected]")["value"]).to eq("fleet")
    expect(page.at_css("#vm_request_name")["value"]).to eq("stg-fleet")
    another_request!
    press("instance", { **defaults, fixed: "1" })
    open_step("instance")
    expect(page.at_css("#vm_request_tenant_fixed").text).to eq("fleet")
    Tenant.find_by!(key: "fleet").update!(state: "deleting")
    open_step("instance")
    expect(page.at_css("#vm_request_tenant_fixed")).to be_nil
    expect(page.css("select#vm_request_tenant option[selected]").text).to eq("Choose a tenant")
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

  describe "the hostname (HOSTNAME-FIELD, VM-DNS-ZONE)" do
    def domains = page.css("select#vm_request_dns_zone option").map { [ _1["value"], _1.text, _1["selected"].present? ] }

    # The list the script opens, by its headings: { heading => [domain, or [domain] for one behind Show more] }.
    def listed = page.css("#vm_request_domains [role=group]").to_h { |group| [ group.at_css(".hn-head").text, group.css("[role=option]").map { _1.key?("data-later") ? [ _1.text ] : _1.text } ] }

    it "has the one domain Cloudflare's last check reached chosen, with nothing to open" do
      open_step("instance", tenant: "fleet")
      expect(page.at_css("label[for=vm_request_name]").text).to eq("Hostname")
      expect(page.at_css("#vm_request_domain").then { [ _1.name, _1.text ] }).to eq(%w[div .example.net])
      expect(page.at_css("input[type=hidden]#vm_request_dns_zone")["value"]).to eq("example.net")
      expect(page.css("select#vm_request_dns_zone, #vm_request_domain_fixed, [data-controller=hostname]")).to be_empty
      ask(review: true)
      expect(page.css("#review_instance dd").first.text).to eq("stg-fleet.example.net")
    end

    it "chooses none of several, refuses a request without one or with one the check didn't reach, and writes the one chosen" do
      cloudflare_checked!("example.net", "example.org")
      open_step("instance", tenant: "fleet")
      expect(domains).to eq([ [ "", "Choose a domain", true ], [ "example.net", ".example.net", false ], [ "example.org", ".example.org", false ] ])
      expect(page.at_css("#vm_request_domain_fixed").text).to eq("The domain can’t be changed later")
      ask
      expect(problem("vm_request_dns_zone")).to eq("Choose a domain")
      expect(problem("vm_request_name")).to be_nil
      expect(page.at_css("#vm_request_dns_zone").then { [ _1["aria-invalid"], _1["autofocus"], _1["aria-describedby"] ] }).to eq([ "true", "autofocus", "vm_request_dns_zone_error vm_request_domain_fixed" ])
      expect(page.at_css("button#vm_request_domain")["aria-describedby"]).to eq("vm_request_dns_zone_error vm_request_domain_fixed")
      ask(name: "9", dns_zone: "elsewhere.org")
      expect(problem("vm_request_name")).to start_with("Hostname must be 2 to 63")
      expect(problem("vm_request_dns_zone")).to eq("elsewhere.org isn't a domain the Cloudflare token reached at its last check: choose another")
      expect(domains.find(&:last)).to be_nil.or eq([ "", "Choose a domain", true ])
      expect(ChangeRequest.count).to eq(0)
      ask(dns_zone: "example.org")
      expect(ChangeRequest.sole.file_operations.sole.last.body).to include(%(dns_zone         = "example.org"))
    end

    it "lists the domains instances use first, the most used one at the top, then a few of the others, with a search from six" do
      cloudflare_checked!(*%w[a b c d e].map { "#{_1}.example" })
      open_step("instance", tenant: "fleet")
      expect(listed).to eq("All domains" => %w[a.example b.example c.example d.example e.example])
      expect(page.css("#vm_request_domains input, #vm_request_domains button")).to be_empty

      cloudflare_checked!(*("a".."l").map { "#{_1}.example" })
      { "one" => "k.example", "two" => "c.example", "three" => "k.example", "four" => "gone.example" }.each { |name, domain| Instance.create!(tenant: "fleet", name:, address: "module.#{name}", dns_name: "#{name}.#{domain}") }
      open_step("instance", tenant: "fleet")
      expect(listed).to eq("Used here" => %w[k.example c.example], "All domains" => [ "a.example", "b.example", "d.example", "e.example", *%w[f g h i j l].map { [ "#{_1}.example" ] } ])
      expect(page.at_css("#vm_request_domains input").then { [ _1["placeholder"], _1["name"] ] }).to eq([ "Search 12 domains", nil ])
      expect(page.at_css("#vm_request_domains button").text).to eq("Show 6 more")
    end

    # An instance made before is <name>-vm, and keeps it: only new ones are their name.
    it "names the instance <name>.<domain>, in DNS and in what first boot gives it" do
      ask
      expect(ChangeRequest.sole.files.first["write"]).to include("name" => "stg-fleet", "dns_name" => "stg-fleet")
      expect(ChangeRequest.sole.file_operations.sole.last.body).to include(%(  dns_name         = "stg-fleet"\n), %(  hostname   = "stg-fleet"\n  dns_name   = "stg-fleet"\n  domain     = "example.net"\n))
      expect(Generated::InstanceFile.full_dns_name(ChangeRequest.sole.files.first["write"])).to eq("stg-fleet.example.net")
    end

    it "refuses a name every machine reads as something else, and one that is a public app's in the same domain only" do
      %w[localhost wpad isatap placement].each do |name|
        ask(name:)
        expect(problem("vm_request_name")).to eq("Hostname is reserved")
      end
      cloudflare_checked!("example.net", "example.org")
      services!("fleet", "edge", tunnel_services(route("shop.example.net", "web")))
      ask(name: "shop", dns_zone: "example.net")
      expect(problem("vm_request_name")).to eq("shop.example.net is a public hostname on edge. Choose another name")
      ask(name: "shop", dns_zone: "example.org")
      expect(ChangeRequest.sole.instance_name).to eq("shop")
    end

    it "refuses a name that is one of the domains itself" do
      cloudflare_checked!("example.net", "staging.example.net")
      ask(name: "staging", dns_zone: "example.net")
      expect(problem("vm_request_name")).to eq("staging.example.net is a domain of its own. Choose another name")
    end

    it "says on Review that the domain has a wildcard record, and refuses nothing for it" do
      ask(review: true)
      expect(page.at_css("#review_wildcard")).to be_nil
      Integration.for("cloudflare").then { |row| row.update_columns(check_results: row.check_results.each { _1["zone"]&.store("wildcard", "yes") }) }
      ask(review: true)
      expect(page.at_css("#review_wildcard").text).to eq("This domain has a wildcard record, *.example.net. This name gets its own.")
      expect(page.css(".rs .field-error > span")).to be_empty
    end

    it "refuses a service here a public hostname that is an instance's, this one's too" do
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "c" * 40)
      vm_access!
      Instance.create!(tenant: "fleet", name: "web", address: "module.web", in_git: true, in_state: true, dns_name: "web.example.net")
      { "stg-fleet.example.net" => "stg-fleet.example.net is this instance's own hostname. Choose another here, or another name for it",
        "web.example.net" => "web.example.net is web's DNS name. Choose another. Open it" }.each do |hostname, words|
        ask(services: cards("plausible", inputs: { plausible: { hostname: } }))
        expect(page.css("#card_plausible .field-error > span").map { _1.text.squish }).to eq([ words ])
      end
      ask(services: cards("plausible", inputs: { plausible: { hostname: "stats.example.net" } }))
      expect(ChangeRequest.sole.files.last.dig("services", "services", "plausible", "hostname")).to eq("stats.example.net")
      # Which the next instance can't be called then.
      another_request!
      ask(name: "stats")
      expect(problem("vm_request_name")).to eq("stats.example.net is a public hostname in change ##{ChangeRequest.sole.id}. Choose another name. Open it")
    end

    it "offers no Continue, with a link to the integration, until Cloudflare passes a check" do
      integration = Integration.for("cloudflare")
      integration.update_columns(last_check_state: nil, check_results: [])
      open_step("instance", tenant: "fleet")
      expect(page.at_css("select#vm_request_dns_zone")).to be_nil
      expect(page.at_css("#no_zone").text).to include("Cloudflare isn't checked yet: run its connection test in Settings, Integrations.")
      expect(page.at_css("#no_zone a")["href"]).to eq(edit_integration_path("cloudflare"))
      expect(page.at_css("#continue")).to be_nil
      ask
      expect(response.request.path).to end_with("/instance")
      expect(ChangeRequest.count).to eq(0)

      integration.update_columns(last_check_state: "failed", last_checked_at: Time.current)
      open_step("instance")
      expect(page.at_css("#no_zone").text).to include("Cloudflare's last connection test failed")
      # A token saved after the last passing check isn't the one it checked.
      cloudflare_checked!("example.net").update_columns(last_checked_at: 1.day.ago)
      open_step("instance")
      expect(page.at_css("select#vm_request_dns_zone")).to be_nil
    end
  end

  it "makes the VM in a new tenant's own root, offering only new tenants that can take one, and says why the others can't (ADR 0023 point 4)" do
    new_tenant!("homealert", posture: "private", vlan_id: 2901, subnet: "10.29.192.0/28", state: "creating")
    new_tenant!("web", posture: "public", vlan_id: 2802, subnet: "10.28.192.16/28", state: "ready", interface_identifier: "opt11") # root not written yet
    open_step("instance")
    options = page.css("select#vm_request_tenant option").to_h { [ _1["value"], [ _1.text, _1["disabled"].present? ] ] }
    expect(options).to eq("" => [ "Choose a tenant", false ], "fleet" => [ "fleet", false ], "homealert" => [ "homealert (creating)", true ], "shadetree" => [ "shadetree", false ],
                          "web" => [ "web (root not written yet)", true ]) # never a legacy tenant
    expect(page.at_css("select#vm_request_tenant option[selected]").text).to eq("Choose a tenant") # the first that can take one isn't chosen for him

    open_step("instance", tenant: "legacy/platform") # by its address, for a tenant that can't take one: says why at once, chosen for nobody
    expect(page.at_css("#tenant_refused").text.squish).to include("is a legacy tenant: it takes no new instances. Request the instance in a new tenant.")
    expect(page.at_css("#tenant_refused a")["href"]).to eq(legacy_tenant_path("platform"))
    expect(page.at_css("select#vm_request_tenant option[selected]").then { [ _1["value"], _1.text ] }).to eq([ "", "Choose a tenant" ])
    expect(page.css("[id$=_error]")).to be_empty # nothing else yet
    { "homealert" => "homealert isn't ready yet (creating): request the instance once it is.", "web" => "web has no instance root yet: Write its root, on its page, first.",
      "legacy/fleet" => "fleet (Legacy) is a legacy tenant", "../fleet" => "Tenant isn't a tenant", "" => "Tenant is required" }.each do |tenant, words|
      ask(tenant:, name: "ci")
      expect(problem("vm_request_tenant")).to include(words)
    end
    expect(ChangeRequest.count).to eq(0)

    ask(name: "ci")
    change = ChangeRequest.sole
    expect(change.files.first.dig("write", "network")).to eq("tenant")
    expect(change.file_operations.sole.last.content).to include("network_id       = module.placement.tenant_network_id")
  end

  it "refuses a request once the tenant's /28 is full, counting VMs on their way" do
    allow_any_instance_of(Tenant).to receive(:vm_count).and_return(13)
    open_step("instance")
    expect(page.at_css("select#vm_request_tenant option[value=fleet]").text).to eq("fleet (full)")
    ask
    expect(problem("vm_request_tenant")).to include("fleet is full: it has room for 13 instances.")
    expect(ChangeRequest.count).to eq(0)
  end

  it "checks the name: a hostname, not reserved, not a VM or a request in any tenant, saying where (ADR 0023 point 8)" do
    taken = Instance.create!(tenant: "legacy/shadetree", name: "taken", address: "module.taken", in_git: true, in_state: true)
    Instance.create!(tenant: "legacy/shadetree", name: "gone", address: "module.gone", in_git: true, removed_at: 1.day.ago)
    ask(name: "other")
    other = ChangeRequest.sole
    another_request!
    # A retired instance's kept volumes, in any root: the datastore's volumes/kept/ is theirs (VOLUME-DISKS).
    Volume.create!(tenant: "legacy/shadetree", address: "vsphere_virtual_disk.kept_data", path: "volumes/kept/data.vmdk", name: "data", volumes_file: "kept", observed_at: Time.current)
    {
      "kept" => "kept's volumes are still kept in tenant shadetree (Legacy): delete them, or choose another name",
      "-x" => "must be 2 to 63", "a" => "must be 2 to 63", "placement" => "is reserved", "taken" => "taken is already an instance in tenant shadetree (Legacy). Open it",
      "other" => "other is already requested in tenant fleet (change ##{other.id}). Open it"
    }.each do |name, message|
      ask(name:)
      expect(problem("vm_request_name")).to include(message), name
      expect(page.at_css("#vm_request_name")["aria-invalid"]).to eq("true")
    end
    ask(name: "taken")
    expect(page.at_css("#vm_request_name_error a")["href"]).to eq(instance_path(taken))
    ask(name: "other")
    expect(page.at_css("#vm_request_name_error a")["href"]).to eq(change_request_path(other))
    ask(name: "gone") # a retired VM's name is free again
    expect(ChangeRequest.count).to eq(2)
  end

  it "takes a custom size, or one from the catalog with its own disk, and refuses sizes it doesn't know" do
    ask(size: "custom", vcpus: "2", memory_gb: "3", disk_gb: "60")
    expect(ChangeRequest.last.file_operations.sole.last.body).to include("num_cpus         = 2", "memory           = 3072", "disk_gb          = 60")
    another_request!
    # A catalog size brings its own disk: one typed under Custom before it was picked, and hidden since, isn't used.
    ask(name: "bigger", vcpus: "8", memory_gb: "x", disk_gb: "80")
    expect(ChangeRequest.last.file_operations.sole.last.body).to include("num_cpus         = 1", "memory           = 2048", "disk_gb          = 40")
    another_request!
    ask(name: "x1", size: "")
    expect(problem("vm_request_size")).to eq("Size is required")
    expect(page.at_css("#vm_request_size_#{small.id}")["autofocus"]).to be_present
    ask(name: "x1", size: "999999")
    expect(problem("vm_request_size")).to eq("Size isn't in the catalog")
    ask(name: "x1", size: "custom", vcpus: "0", memory_gb: "", disk_gb: "1.5")
    expect([ problem("vm_request_vcpus"), problem("vm_request_memory_gb"), problem("vm_request_disk_gb") ])
      .to match([ "vCPU must be a whole number from 1 to 256", "Enter the memory in GB", a_string_starting_with("Disk must be a whole number") ])
    expect(page.at_css("#vm_request_disk_gb")["value"]).to eq("1.5") # as typed, to put right
    InstanceType.delete_all
    open_step("instance")
    expect(page.at_css("#vm_request_size_custom")["checked"]).to be_present
    expect(page.text).to include("Add sizes in Settings")
  end

  it "says nothing of capacity while it fits, refuses over it, and needs a yes past 80%, for that size alone (FR-2.1)" do
    press("instance", defaults)
    open_step("instance")
    expect(page.text).not_to match(/Fits|80%/)
    ask(size: "custom", vcpus: "2", memory_gb: "40", disk_gb: "40")
    expect(problem("vm_request_capacity")).to eq("Memory would need 40 GB. The host has 32 GB.")
    ask(size: "custom", vcpus: "2", memory_gb: "27", disk_gb: "40")
    expect(page.at_css("#vm_request_warning").text.squish).to eq("Memory would reach 27 of 32 GB (84%). Go ahead anyway")
    ask(size: "custom", vcpus: "2", memory_gb: "27", disk_gb: "40", accept_warning: "1", name: "a") # the yes is kept, whatever else is wrong
    expect(page.at_css("#vm_request_accept_warning")["checked"]).to be_present
    draft.update!(form: draft.form.merge("name" => "stg-fleet", "memory_gb" => "28")) # another size than the one it was for
    open_step("instance")
    expect(page.at_css("#vm_request_warning").text).to include("28 of 32 GB")
    expect(page.at_css("#vm_request_accept_warning")["checked"]).to be_nil
    expect(ChangeRequest.count).to eq(0)
    ask(size: "custom", vcpus: "2", memory_gb: "27", disk_gb: "40", accept_warning: "1")
    expect(ChangeRequest.count).to eq(1)
    HostCapacity.delete_all
    another_request!
    ask(name: "later")
    expect(problem("vm_request_capacity")).to eq("The host's totals aren't set. Set them in Settings")
  end

  it "refuses every request until a default image is set" do
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return(nil)
    ask
    expect(page.at_css("#no_image").text).to include("No image is set up")
    expect(page.at_css("#continue")).to be_nil
    expect(ChangeRequest.count).to eq(0)
  end

  it "backs the name with the database: two current instances of one name in any tenants are refused (ADR 0023 point 8)" do
    Instance.create!(tenant: "legacy/fleet", name: "racing", address: "module.racing")
    expect { Instance.insert!({ tenant: "fleet", name: "racing", address: "module.racing" }) }.to raise_error(ActiveRecord::RecordNotUnique, /index_instances_current_name/)
  end

  it "checks again under a lock, so two requests at once can't both take a name (review R89-6)" do
    ask(review: true)
    kept = draft
    form = kept.request
    allow(form).to receive(:valid?).and_return(true, false) # another request took it in between
    expect(form.submit!(actor: operator, draft: kept, seen: form.review.fingerprint)).to be_nil
    expect(ChangeRequest.count).to eq(0)
  end

  # The Services step (SERVICES-MARKETPLACE; mockups request-steps-services*.html): any catalog service, what it needs added
  # and locked, written to the VM's services file in the same change and installed once the apply creates it.
  describe "the Services step" do
    let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
    let(:postgres) { { app_user: "stg_fleet", app_databases: "stg_fleet_production, stg_fleet_production_cache", app_password: "STG_FLEET_DB" } }

    def card(role) = page.at_css("#card_#{role}")

    def show_services!
      press("instance", defaults)
      press("volumes")
      follow
    end

    def bucket! = Integration.transaction { Integration.for("backup_bucket").change!(settings: { bucket: "op-works-backups" }, secret: BackupBundle.credential, actor: operator) }

    it "offers no service before a plan has recorded the catalog, and Skip goes on" do
      show_services!
      expect(page.at_css("#no_services").text).to include("No services yet. Refresh on Instances")
      expect(page.at_css("#continue").text).to eq("Skip")
      StoredCatalog.create!(commit_sha: "a" * 40, entries: { "docker" => "name: other\n" }, synced_at: Time.current) # recorded, but no longer checks
      open_step("services")
      expect(page.css(".pk")).to be_empty
      draft.update!(form: draft.form.merge("selected" => [ "docker" ])) # picked while there was a catalog
      expect(draft.request.check("services")).to be(false)
      expect(draft.request.tap { _1.check("services") }.errors.first.message).to include("until a plan has recorded them")
      ask(services: {})
      expect(ChangeRequest.sole.paths.size).to eq(1)
    end

    it "refuses services ticked on a page whose catalog can't be read any more, rather than sending the request without them" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      show_services!
      StoredCatalog.delete_all
      press("services", cards("docker", "no such/role", inputs: { postgres: { app_password: "hunter2" } }))
      follow
      expect(response.request.path).to end_with("/services")
      expect(problem("vm_request_services")).to eq("No services can be chosen until a plan has recorded them. Refresh on Instances")
      expect(draft.form.to_json).not_to include("hunter2")
      open_step("instance")
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      open_step("services")
      expect(page.at_css("#vm_request_services_docker")["checked"]).to be_present # still ticked once it is back
      StoredCatalog.delete_all
      open_step("services")
      expect(page.at_css("#continue").text).to eq("Skip") # pressed knowingly, it goes on with none
      press("services")
      follow
      expect(response.request.path).to end_with("/review")
    end

    it "says Instance access isn't set up, in place of the cards" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      show_services!
      Integration.for("vm_access").destroy! # since its first step
      open_step("services")
      expect(page.at_css("#no_access").text).to include("Services can’t be installed until Instance access is set up.")
      expect(page.css(".pk")).to be_empty
      press("services", cards("docker"))
      follow
      expect(response.request.path).to end_with("/services")
      expect(draft.form["selected"]).to eq([ "docker" ])
      press("services", {}, button: { go: "volumes" })
      expect(draft.form["selected"]).to eq([ "docker" ]) # going back drops nothing
      press("services") # Skip
      follow
      expect(response.request.path).to end_with("/review")
      expect(draft.form["selected"]).to eq([])
    end

    it "shows the catalog's cards, PostgreSQL's inputs and backups, and adds and locks what a service needs" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      show_services!
      # Not the GitHub runner (RUNNER-REGISTRATION-SCOPE): its target is chosen on the instance's Services tab.
      expect(page.css(".pk b").map(&:text)).to eq([ "Docker", "PostgreSQL", "Plausible", "Fleet agent" ])
      expect(page.css(".mk-cat").map { _1.text.squish }).to eq([ "All 4", "Runtime 1", "Databases 1", "Monitoring 1", "Agents 1" ])
      expect(page.at_css("label[for=vm_request_inputs_postgres_app_password]").text).to eq("Password (name of a saved secret)")
      expect(page.css("#vm_request_backups_choice option").map(&:text)).to eq([ "Weekly", "Daily", "Monthly", "Continuous (pgBackRest)", "None" ])
      expect(page.at_css("#vm_request_backups_choice option[selected]")["value"]).to eq("pg_dump:weekly")
      expect(page.at_css("#vm_request_backups_at")["value"]).to eq("03:00")
      expect(card("docker").at_css(".pk-d").text).to eq(catalog.fetch("docker").short)
      expect(page.css(".rs-disk")).to be_empty # no volume: nothing to choose

      ask(services: cards("postgres", "plausible", inputs: { postgres: }, backups: { choice: "pg_dump:daily", at: "01:30" }))
      docker = page.at_css("#vm_request_services_docker")
      expect([ docker["checked"], docker["disabled"] ]).to eq(%w[checked disabled])
      expect(page.at_css("[data-service-picker-target=lock][data-for=docker]").key?("hidden")).to be(false)
      expect(card("docker").at_css(".pk-d").text).to eq("Needed to run PostgreSQL and Plausible.")
      expect(page.at_css("[data-service-picker-target=lock][data-for=postgres]").key?("hidden")).to be(true)
      expect(page.at_css("#vm_request_inputs_postgres_app_user")["value"]).to eq("stg_fleet")
      expect(page.at_css("#vm_request_backups_choice option[selected]")["value"]).to eq("pg_dump:daily")
      # Every card's own problems at once.
      expect(problem("vm_request_backups")).to eq("Backups need the Backup bucket. Set it up, or choose None")
      expect(problem("vm_request_inputs_postgres_app_password")).to eq("STG_FLEET_DB isn't set. Set it in Settings")
      expect(problem("vm_request_inputs_plausible_hostname")).to eq("Public hostname is required")
    end

    it "says what outbound access a service needs in a tenant that lets nothing out, and not in a public one" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      show_services!
      expect(card("plausible").at_css(".rs-callout").text.squish).to start_with("Needs outbound access to ghcr.io and pkg-containers.githubusercontent.com and Docker Hub")
      expect(card("plausible").at_css(".rs-callout a")["href"]).to eq(tenant_path("fleet", tab: "access"))
      another_request!
      press("instance", { **defaults, tenant: "shadetree" })
      press("volumes")
      follow
      expect(page.css(".pk .rs-callout")).to be_empty
    end

    it "writes the services file beside the instance's in one change, with PostgreSQL's backups, and says why it can't" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      problems = lambda do |inputs, backups = { choice: "none" }|
        ask(services: cards("postgres", inputs: { postgres: inputs }, backups:))
        page.css("#card_postgres .field-error > span").map { _1.text.squish }
      end
      expect(problems.(postgres.except(:app_user))).to eq([ "Application user is required", "STG_FLEET_DB isn't set. Set it in Settings" ])
      expect(problems.(postgres.merge(app_password: "ANSIBLE_X"))).to eq([ "ANSIBLE_X can't be a service secret's name: Ansible, ssh, git or Python reads it" ])
      ServiceSecret.put!(name: "STG_FLEET_DB", value: "the database password", actor: operator)
      expect(problems.(postgres.merge(app_user: "No Good"))).to eq([ "Application user isn't valid" ])
      expect(problems.(postgres.merge(kamal_network: "kamal"))).to eq([ "Set Kamal network and Kamal network's subnet together" ])
      expect(page.at_css("#card_postgres details")["open"]).not_to be_nil
      bucket!
      expect(problems.(postgres, { choice: "pg_dump:daily", at: "soon" })).to eq([ "Type the backups' time as HH:MM" ])
      %w[pg_dump:hourly tape pg_dump].each { |choice| expect(problems.(postgres, { choice:, at: "03:00" })).to eq([ "Choose how often to back up" ]) }
      expect(ChangeRequest.count).to eq(0)

      ask(services: cards("postgres", inputs: { postgres: }, backups: { choice: "pgbackrest", at: "04:00" }))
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
      ask(services: { shown: "1", selected: "x", inputs: "y", backups: "z", disks: "w" })
      expect(ChangeRequest.sole.paths.size).to eq(1)
      another_request!
      ask(name: "stg-box", services: cards("docker", "github_runner", "nope", inputs: { github_runner: { target: "org:example-org", runners: "1", labels: "ci" } }))
      expect(ChangeRequest.last.services_file["services"]).to eq("docker" => {}) # the runner is installed from the Services tab (RUNNER-REGISTRATION-SCOPE)
    end

    # FLEET-AGENT-SERVICE: picked at request, the agent is in the services file and installs with the others after the
    # apply; nothing is pre-registered and no token is held before then.
    it "writes the fleet agent to the services file like any service, once fleet-cmdb is set up" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      show_services!
      expect(page.at_css("#vm_request_services_fleet_agent")["disabled"]).to be_nil
      ask(services: cards("fleet_agent"))
      expect(card("fleet_agent").at_css(".field-error > span").text.squish).to eq("The fleet agent needs fleet-cmdb. Set it up, or untick it")
      expect(ChangeRequest.count).to eq(0)

      Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan", dashboard_url: "https://fleet.example.com" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }
      stub_fleet_releases(tags: %w[0.1.1 0.2.0 0.3.0])
      ask(services: cards("fleet_agent"), fleet_token: "fleet_prereg_#{'t' * 40}") # a pasted token isn't a field: ignored, never kept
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
      Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan", dashboard_url: "https://fleet.example.com" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }
      stub_fleet_releases(tags: %w[0.1.1 0.2.0 0.3.0])
      show_services!
      select = page.at_css("select#vm_request_inputs_fleet_agent_version")
      expect(select["name"]).to eq("vm_request[inputs][fleet_agent][version]")
      expect(select.css("option").map(&:text)).to eq([ "0.3.0 (latest)", "0.2.0", "0.1.1" ])
      expect(select.at_css("option[selected]")["value"]).to eq("0.3.0")
      ask(services: cards("fleet_agent", inputs: { fleet_agent: { version: "0.1.1" } }))
      expect(ChangeRequest.sole.services_file["services"]).to eq("fleet_agent" => { "version" => "0.1.1" })
      ChangeRequest.sole.destroy!
      another_request!
      ask(services: cards("fleet_agent", inputs: { fleet_agent: { version: "0.0.9" } }))
      expect(problem("vm_request_inputs_fleet_agent_version")).to include("Fleet agent 0.0.9 isn't a release fleet-cmdb offers for this instance: choose one of 0.3.0, 0.2.0, 0.1.1")

      stub_request(:get, Integrations::FleetReleases::TAGS).to_timeout
      ask(services: cards("fleet_agent"))
      expect(page.at_css("select#vm_request_inputs_fleet_agent_version")["disabled"]).to be_present
      expect(problem("vm_request_inputs_fleet_agent_version")).to include("fleet-cmdb's agent releases can't be read, so the release to install can't be chosen: Couldn't reach GitHub")
      expect(ChangeRequest.count).to eq(0)
    end

    it "doesn't offer the fleet agent where no release supports the family (ADR 0020)" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      stub_const("VmRequest::FAMILY", "ubuntu2604")
      allow(ImageFamilies).to receive(:[]).and_call_original
      allow(ImageFamilies).to receive(:[]).with("ubuntu2604").and_return(ImageFamilies["ubuntu2604"].with(fleet_agent_since: nil))
      show_services!
      expect(page.at_css("#vm_request_services_fleet_agent")["disabled"]).to eq("disabled")
      expect(page.css(".pk.gated").map { _1.text.squish }).to include(a_string_including("Not offered", "No agent release supports Ubuntu 26.04 LTS yet."), a_string_including("Plausible", "Not available on Ubuntu 26.04 LTS yet."))
      ask(services: cards("fleet_agent", "docker"))
      expect(ChangeRequest.sole.services_file["services"]).to eq("docker" => {}) # never chosen
    end
  end
end
