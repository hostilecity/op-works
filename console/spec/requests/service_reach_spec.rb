require "rails_helper"

# What a service must reach that its tenant can't yet (SERVICE-REACH; mockups reach-*.html): in the install dialog, in Request
# instance, and on the page of the change that allows it.
RSpec.describe "What a service must reach", :request_steps, :signed_in, type: :request do
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let!(:small) { InstanceType.create!(name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 40) }
  let(:defaults) { { family: "debian13", tenant: "payments", name: "web-1", size: small.id.to_s } }
  let(:queue) { @queue }

  def instance!(name, tenant) = Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, network: "tenant", power_state: "on", dns_name: "#{name}.example.net", family: "debian13", observed_at: Time.current)

  def aliases!(*names) = names.each { OpnsenseAlias.create!(name: _1, alias_type: "host", seen_at: Time.current) }

  def rules!(tenant, egress: {}, state: "applied")
    state_of = { "tenant" => tenant, "vms" => {}, "rules" => [], "egress" => egress.each_with_index.map { |(name, port), i| { "id" => format("e%06x", i + 1), "alias" => name, "ports" => port, "protocol" => "TCP" } } }
    ChangeRequest.new(root: "network", kind: "access", title: "Change tenant #{tenant}'s rules", state:, files: [ { "tenant_access" => { "tenant" => tenant, "state" => state_of } } ], target_path: Generated::TenantAccessFile.path_for(tenant),
                      merge_sha: ("a" * 40 if state == "applied"), merged_at: (Time.current if state == "applied"), **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
  end

  def dialog(service = "postgres", on: queue)
    get instance_path(on, tab: "services", install: service)
    page.at_css("#service_dialog")
  end

  # The rows shown, as they read.
  def rows(within = page) = within.css("#reach li").reject { _1.key?("hidden") }.map { _1.text.squish }

  def ticks(within = page) = within.css("#reach li").reject { _1.key?("hidden") }.map { _1.at_css("input[type=checkbox]")&.key?("checked") }

  def shown?(css) = page.at_css(css).then { _1 && !_1.key?("hidden") }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "a" * 40)
    new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt8")
    new_tenant!("shop", posture: "public", root_written: true, interface_identifier: "opt9")
    @queue = instance!("queue-1", "payments")
    InstanceService.create!(tenant: "payments", name: "queue-1", state: "generated", services: { "docker" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
    vm_access!
    Integration.transaction do
      Integration.for("backup_bucket").change!(settings: { bucket: "backups-example" }, secret: BackupBundle.credential, actor: operator)
      infrastructure_app!("hostilecity/op-works", actor: operator)
    end
    ServiceSecret.put!(name: "PAY_DB_PASSWORD", value: "x" * 20, actor: operator)
  end

  let(:inputs) { { postgres: { app_user: "pay", app_databases: "pay_production", app_password: "PAY_DB_PASSWORD" } } }

  describe "Install" do
    it "lists what is missing, ticked, each once, and what is in place in one line" do
      aliases!("Debian", "Docker_Hub", "CloudFront", "Google_APIS")
      rules!("payments", egress: { "Debian" => "80" })
      dialog
      expect(page.at_css("#reach_part h3").text).to eq("What payments can't reach yet")
      expect(rows).to eq([ "Docker Hub To find PostgreSQL's image Without it the install fails. Docker_Hub 443", "Docker Hub's downloads Also opens other sites on CloudFront Without it the install fails. CloudFront 443", "Google storage For backups Without it the install fails. Google_APIS 443" ])
      expect(ticks).to eq([ true, true, true ])
      expect(page.at_css("#reach_rest").text.squish).to eq("Allowed in this change, for every instance in payments. In place already: Debian.")
      expect(page.at_css("#reach_busy")).to be_nil
      expect(page.css(".svc-callout, #tunnel_outbound")).to be_empty # the older words are gone

      post install_service_instance_path(queue), params: { services_request: { service: "postgres", inputs:, reach: { "docker-hub-443-tcp" => { on: "1" }, "docker-hub-s-downloads-443-tcp" => { on: "1" }, "google-storage-443-tcp" => { on: "0" } } } }
      change = ChangeRequest.order(:id).last
      expect(response).to redirect_to(change_request_path(change))
      expect(change.recorded_paths).to eq(%w[tf-config/tenants/payments/instance_queue-1.services.yml tf-config/projects/network/access_tenant_payments.tf])
      expect(change.reach_rules.map { _1.values_at("to", "alias") }).to eq([ [ "Docker Hub", "Docker_Hub" ], [ "Docker Hub's downloads", "CloudFront" ] ])
      get tenant_path("payments", tab: "access")
      expect(page.css("main").text).to include("CloudFront") # its open change is the tenant's too
    end

    it "shows a refused form as it was ticked" do
      aliases!("Docker_Hub", "Debian")
      post install_service_instance_path(queue), params: { services_request: { service: "postgres", inputs: {}, reach: { "docker-hub-443-tcp" => { on: "0" }, "debian-80-tcp" => { on: "1" }, "google-storage-443-tcp" => { alias: "Debian" }, "x" => "y" } } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(ticks).to eq([ true, false, nil, nil ])
      expect(page.at_css("#reach_google-storage-443-tcp option[selected]").text).to eq("Debian")
      post install_service_instance_path(queue), params: { services_request: { service: "postgres", inputs: { "postgres" => { app_user: "pay", app_databases: "pay", app_password: "PAY_DB_PASSWORD" } }, backups: { choice: "none" }, reach: { "google-storage-443-tcp" => { alias: "Gone" }, "docker-hub-s-downloads-443-tcp" => { alias: "Gone" } } } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("dialog").text).to include("OPNsense has no alias Gone: make it there, then Sync now")
    end

    it "names the alias to make where OPNsense has none, and takes another" do
      aliases!("Debian", "Docker_Hub", "CloudFront", "Backups")
      dialog
      none = page.css("#reach li").find { _1.text.include?("Google storage") }
      expect(none.text.squish).to start_with("No alias Google storage For backups Make Google_APIS in OPNsense for oauth2.googleapis.com, storage.googleapis.com, then Sync now. Or use another:")
      expect(none.css("option").map(&:text)).to eq([ "Choose an alias", "Backups", "CloudFront", "Debian", "Docker_Hub" ])
      expect(none.at_css("button")["form"]).to eq("reach_sync")
      sync = page.at_css("form#reach_sync")
      expect([ sync["data-turbo-frame"], sync.css("input[name]").map { _1["name"] } - %w[authenticity_token] ]).to eq([ "reach_frame", %w[instance_id install] ])
      post install_service_instance_path(queue), params: { services_request: { service: "postgres", inputs:, reach: { "google-storage-443-tcp" => { alias: "Backups" } } } }
      expect(ChangeRequest.order(:id).last.reach_rules.sole).to include("to" => "Google storage", "alias" => "Backups", "ports" => "443")
      OpnsenseAlias.update_all(missing_since: Time.current)
      ChangeRequest.order(:id).last.update_columns(state: "rejected")
      post install_service_instance_path(queue), params: { services_request: { service: "postgres", inputs:, reach: { "google-storage-443-tcp" => { alias: "Backups" } } } }
      expect(page.at_css("#service_dialog [role=alert]").text.squish).to eq("Nothing was opened. OPNsense has no alias Backups: make it there, then Sync now.")
    end

    it "syncs the aliases without leaving the dialog, and follows it" do
      Integration.transaction { Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator) }
      dialog
      expect(rows.first).to include("OPNsense's aliases aren't read yet. Sync now.")
      post sync_aliases_path, params: { instance_id: queue.id, install: "postgres" }
      expect(response).to redirect_to(instance_path(queue, tab: "services", install: "postgres"))
      follow_redirect!
      run = Run.find_by!(job_type: "alias_sync")
      expect(page.at_css("#reach_frame turbo-cable-stream-source")["signed-stream-name"]).to eq(Turbo::StreamsChannel.signed_stream_name([ run, :state ]))
      expect(page.at_css("#reach li button").then { [ _1.text, _1.key?("disabled") ] }).to eq([ "Syncing…", true ])
      expect(page.at_css("#reach_unread")).to be_nil
      run.update_columns(state: "failed", failure_reason: "error")
      dialog
      expect(page.at_css("#reach_unread").text).to start_with("The last sync failed: ")
      run.update_columns(state: "queued", failure_reason: nil)
      dialog
      expect(Run::PARTS["alias_sync"]).to eq([ page.at_css("turbo-frame:has(#reach)")["id"] ])
      post sync_aliases_path, params: { draft_id: SecureRandom.uuid }
      expect(response).to redirect_to(instances_path)
    end

    it "gives the reason in the button's place while another change has the tenant's rules, but not when nothing is missing" do
      aliases!("Debian", "Docker_Hub", "CloudFront", "Google_APIS")
      open = rules!("payments", state: "waiting_for_approval")
      dialog
      expect(rows.second).to eq("Missing Docker Hub To find PostgreSQL's image Docker_Hub 443")
      expect(page.css("#reach input")).to be_empty
      expect(page.at_css("#reach_busy").text.squish).to eq("Another change to payments's rules isn't done yet.")
      expect(page.at_css("#reach_busy a")["href"]).to eq(change_request_path(open))
      expect(page.at_css(".svc-df button[type=submit]").key?("hidden")).to be(true)
      post install_service_instance_path(queue), params: { services_request: { service: "postgres", inputs:, reach: { "docker-hub-443-tcp" => { on: "1" } } } }
      expect(page.at_css("#service_dialog [role=alert]").text.squish).to eq("Nothing was opened. Change ##{open.id} for payments's rules is still open.")

      open.update_columns(state: "rejected")
      rules!("payments", egress: { "Debian" => "80", "Docker_Hub" => "443", "CloudFront" => "443", "Google_APIS" => "443" })
      rules!("payments", state: "proposing")
      dialog
      expect([ shown?("#reach_part"), shown?("#reach_busy"), shown?(".svc-df button[type=submit]") ]).to eq([ false, nil, true ])
      post install_service_instance_path(queue), params: { services_request: { service: "postgres", inputs: } }
      expect(ChangeRequest.order(:id).last).to have_attributes(kind: "services", reach: nil)
    end

    it "shows a public tenant nothing for PostgreSQL, and a tunnel's port alone" do
      edge = instance!("edge", "shop")
      aliases!("Cloudflare")
      dialog(on: edge)
      expect(shown?("#reach_part")).to be(false)
      dialog("cloudflare_tunnel", on: edge)
      expect(rows).to eq([ "Cloudflare The tunnel's connections Without it the install fails. Cloudflare 7844 tcp, udp" ])
      expect(page.at_css("#reach_rest").text.squish).to start_with("Allowed in this change, for every instance in shop.")
      expect(page.at_css("[data-reach-target=inPlace]").key?("hidden")).to be(true)
      dialog(on: Instance.create!(tenant: "legacy/shadetree", name: "old", address: "module.old", in_git: true, in_state: true, dns_name: "old.example.net"))
      expect(page.at_css("#reach_part")).to be_nil # its rules aren't the console's
    end

    it "says that a runner's jobs need more, and that Docker Hub is for later with Docker alone" do
      aliases!("Docker_Hub", "Docker_apt", "Debian")
      dialog("github_runner")
      expect(page.css(".rc-p").last.text).to eq("Jobs need more of GitHub than an alias can hold. A public tenant suits it better.")
      dialog("docker", on: instance!("web-2", "payments"))
      expect(ticks).to eq([ true, true, false, nil ])
      expect(rows.third).to start_with("Docker Hub For images you run later")
    end

    it "lets this tenant into Fleet Security's, which it says" do
      aliases!("Debian", "GitHub_content")
      new_tenant!("fleet", posture: "protected", root_written: true, interface_identifier: "opt10")
      PortExposure.create!(instance: instance!("fleet-1", "fleet"), name: "https", ports: [ "443", "8000:9000" ], protocol: "TCP/UDP")
      Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet-1.example.net", dashboard_url: "https://fleet.example.com" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }
      stub_fleet_releases(url: "https://fleet-1.example.net", tags: %w[0.3.0])
      dialog("fleet_agent")
      expect(rows.last).to eq("Fleet Security Where it reports to Without it the install fails. In fleet, which then takes traffic from payments fleet-1 443, 8000-9000 tcp, udp")
      post install_service_instance_path(queue), params: { services_request: { service: "fleet_agent", reach: { "fleet-security-443-tcp" => { on: "1" }, "debian-80-tcp" => { on: "1" } } } }
      change = ChangeRequest.order(:id).last
      expect(change.recorded_paths.drop(1)).to eq(%w[tf-config/projects/network/access_tenant_payments.tf tf-config/projects/network/access_tenant_fleet.tf])
      change.update_columns(state: "waiting_for_approval", plan_hash: "a" * 64)
      get change_request_path(change)
      expect(page.css("#change_reach > div").map { _1.text.squish }).to eq([ "payments may reachDebianFor every instance in payments, on 80: Debian", "fleet takes trafficFrom payments, to fleet-1For Fleet Security, from every instance in payments, on 443, 8000-9000 tcp, udp" ])
      get tenant_path("fleet", tab: "activity")
      expect(page.css("main").text).to include("Fleet agent")
    end
  end

  describe "Request instance" do
    before do
      allow(Rails.configuration.x.console).to receive(:[]).and_call_original
      allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ label: "debian13-2026-w47", ovf_path: "/rails/storage/images/debian13-2026-w47.ova" })
      HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
      cloudflare_checked!("example.net")
      aliases!("Debian", "Docker_apt", "Docker_Hub", "CloudFront")
      rules!("payments", egress: { "Debian" => "80" })
    end

    def services(**) = cards("postgres", inputs:, backups: { choice: "none" }).merge(**)

    it "has one list for all that is ticked, shown again on Review, and in the change" do
      press("instance", defaults)
      press("volumes")
      follow
      expect(shown?("#reach_part")).to be(false) # nothing is ticked yet
      expect(page.css("#reach li").size).to be > 3 # each that could be, for the script
      press("services", services(reach: { "docker-s-packages-443-tcp" => { on: "1" }, "docker-hub-s-downloads-443-tcp" => { on: "0" } }))
      follow
      expect(page.at_css("#review_reach").text.squish).to eq("payments may reach Docker's packages and Docker HubFor every instance in payments") # one the page didn't have counts as needed
      open_step("services")
      expect(rows.map { _1.split(" Without").first }).to eq([ "Docker's packages To install Docker", "Docker Hub To find PostgreSQL's image", "Docker Hub's downloads Also opens other sites on CloudFront" ])
      expect(ticks).to eq([ true, true, false ])
      draft.update_columns(form: draft.form.merge("deploy_key" => { "public_key" => public_key, "by" => operator.email, "at" => "2026-12-28T15:30:00Z" }))
      open_step("review")
      press("review", button: { seen: page.at_css("input[name=seen]")["value"], deploy_key: page.at_css("#deploy_key_seen")["value"] })
      change = ChangeRequest.order(:id).last
      expect(change.recorded_paths).to eq(%w[tf-config/tenants/payments/instance_web-1.tf tf-config/tenants/payments/instance_web-1.services.yml tf-config/projects/network/access_tenant_payments.tf tf-config/tenants/payments/instance_web-1.deploy.pub])
      expect(change.reach_rules.map { _1["alias"] }).to eq(%w[Docker_apt Docker_Hub])
    end

    it "isn't sent when what the tenant can't reach isn't what Review showed" do
      ask(services: services(reach: { "docker-hub-443-tcp" => { on: "1" } }), review: true)
      seen = page.at_css("input[name=seen]")["value"]
      rules!("payments", egress: { "Debian" => "80", "Docker_Hub" => "443" })
      send_request(seen:)
      expect(ChangeRequest.where(kind: "request")).to be_empty
      expect(page.at_css("#review_reach").text).not_to include("Docker Hub and")
    end

    it "says when the alias chosen for a row has gone from OPNsense" do
      OpnsenseAlias.find_by!(name: "Docker_Hub").destroy!
      ask(services: services(reach: { "docker-hub-443-tcp" => { alias: "Gone" } }))
      expect(response.request.path).to end_with("/services")
      expect(page.at_css("#vm_request_services_error").text.squish).to eq("OPNsense has no alias Gone: make it there, then Sync now")
    end

    it "waits for another change of the tenant's rules, with the reason in the button's place" do
      open = rules!("payments", state: "waiting_for_approval")
      ask(services:)
      expect(response.request.path).to end_with("/services")
      expect(page.at_css("#continue").key?("hidden")).to be(true)
      expect(page.at_css("#reach_busy").text.squish).to eq("Another change to payments's rules isn't done yet.")
      expect(page.at_css("#vm_request_services_error")).to be_nil # said once
      expect(draft.request.tap { _1.check("services") }.errors.sole).to have_attributes(message: "payments's rules are in another change that isn't done yet", options: include(fix: open))
      open.update_columns(state: "rejected")
      Tenant.find_by!(key: "payments").update_columns(state: "creating")
      expect(draft.request.reach.busy.words).to eq("Tenant payments isn't ready yet: change its rules once it is.")
    end

    it "comes back to its own step after a sync" do
      Integration.transaction { Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator) }
      press("instance", defaults)
      post sync_aliases_path, params: { draft_id: request_id }
      expect(response).to redirect_to(vm_request_step_path(request_id, "services"))
    end
  end

  describe "the change's page" do
    let(:change) do
      aliases!("Debian", "Docker_Hub", "CloudFront", "Google_APIS")
      rules!("payments", egress: { "Debian" => "80" })
      ticked = %w[docker-hub-443-tcp docker-hub-s-downloads-443-tcp google-storage-443-tcp].index_with { { "on" => "1" } }
      ServicesRequest.install(instance: queue, service: "postgres", inputs: inputs.deep_stringify_keys, reach: ticked).submit!(actor: operator)
    end

    def show(**columns)
      change.update_columns(**columns) if columns.any?
      get change_request_path(change)
      page
    end

    it "lists the rules beside the service, for the approval" do
      show(state: "waiting_for_approval", plan_hash: "a" * 64, plan_summary: { "plan_hash" => "a" * 64, "rows" => [ { "label" => "Installs", "value" => "PostgreSQL" } ], "effects" => [], "also" => [] })
      expect(page.at_css("#change_reach").text.squish).to eq("payments may reachDocker Hub, its downloads and Google storageFor every instance in payments, on 443: Docker_Hub, CloudFront, Google_APIS")
      expect(page.at_css("#technical_details").text).to include("Folders", "tf-config/projects/network, tf-config/tenants/payments")
      OpnsenseAlias.find_by!(name: "CloudFront").update!(missing_since: Time.current)
      show
      expect(page.at_css("#change_notice").text.squish).to include("OPNsense has no alias CloudFront any more. Make it again and sync, or reject this change.")
      expect(page.at_css("#approve_change")).to be_nil
      show(merge_sha: "c" * 40, merged_at: Time.current)
      expect(page.at_css("#reach_started").text).to eq("It has started, so it can't be rejected.")
      expect(page.at_css("#reject_change")).to be_nil
      expect(page.at_css("#change_notice .now").text).to eq("OPNsense has no alias CloudFront any more. Make it again and sync.")
    end

    it "names the change that comes first, with a link to it" do
      new_tenant!("depot", posture: "protected", root_written: true, interface_identifier: "opt12")
      first = rules!("depot", state: "failed")
      first.update_columns(merge_sha: "d" * 40, merged_at: Time.current)
      show(state: "waiting_for_approval", plan_hash: "a" * 64)
      expect(page.at_css("#change_notice .now").text).to eq("Finish change ##{first.id} first: its firewall rules aren't in place yet.")
      expect(page.at_css("#rules_first a").then { [ _1.text, _1["href"] ] }).to eq([ "Open change ##{first.id}", change_request_path(first) ])
      expect(page.at_css("#approve_change")).to be_nil
      expect(page.at_css("#reject_change")).to be_present
    end

    it "says that the rules stay when the service failed after them" do
      show(state: "failed", merge_sha: "c" * 40, merged_at: Time.current, touched_at: Time.current, failure: "ansible-playbook exited with status 2", reach: change.reach.merge("opened_at" => Time.current.iso8601))
      expect(page.at_css("h1").text).to eq("Install PostgreSQL on queue-1 didn't finish")
      expect(page.css("#change_notice p").map { _1.text.squish }).to eq([ "It failed partway, so queue-1 may be partly changed.", "payments may reach Docker Hub, its downloads and Google storage now. That stays.", "ansible-playbook exited with status 2" ])
      expect(page.at_css("#change_notice button").text).to eq("Try again")
      show(state: "waiting_for_approval", plan_hash: "a" * 64, failure: nil)
      expect(page.at_css("#change_reach small").text).to eq("Allowed already")
    end

    it "leads from a host that can't be reached to where it is allowed" do
      show(state: "rejected")
      tenant = Tenant.by_key("payments")
      path = ->(host) { controller.helpers.reach_allow_path(tenant, host) }
      get path.("production.cloudfront.docker.com")
      expect(page.css("#add_outbound_drawer input[type=checkbox][checked]").map { _1["value"] }).to eq([ "CloudFront" ])
      expect(page.at_css("#add_outbound_drawer input[name='tenant_access_request[ports]']")["value"]).to eq("443")
      expect([ path.("elsewhere.example.com"), path.("deb.debian.org") ]).to all(eq("/tenants/payments?drawer=outbound&tab=access")) # unknown; in place already
      StoredCatalog.latest.update_columns(entries: { "x" => "[" })
      expect(path.("ghcr.io")).to eq("/tenants/payments?drawer=outbound&tab=access")
      StoredCatalog.delete_all
      expect(path.("ghcr.io")).to eq("/tenants/payments?drawer=outbound&tab=access")
    end
  end
end
