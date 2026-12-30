require "rails_helper"

# "Who uses it" on the PostgreSQL tab (POSTGRES-LISTEN; mockups listen-tab.html, listen-change.html, listen-approve.html).
RSpec.describe "Who uses PostgreSQL", :signed_in, type: :request do
  let(:payments) { railed_tenant!("payments", "protected", "private") }
  let(:db) { on_rail!(payments, "db-1", "private") }
  let(:had) { { "app_user" => "pay", "app_databases" => [ "pay_production" ], "app_password" => { "secret" => "PAY_DB_PASSWORD" } } }

  before do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    ServiceSecret.put!(name: "PAY_DB_PASSWORD", value: "only-for-this-spec", actor: operator)
  end

  def page = Nokogiri::HTML5(response.body)

  def installed!(postgres = had, on: db)
    InstanceService.create!(tenant: on.tenant, name: on.name, state: "generated", services: { "docker" => {}, "postgres" => postgres }, commit_sha: "a" * 40, synced_at: 1.day.ago)
  end

  def line = page.css(".set").find { _1.at_css("strong").text == "Who uses it" }

  def tab(instance = db, **query) = get(instance_path(instance, tab: "postgres", **query))

  def hosts = page.css("#about_details dt").find { _1.text == "Hosts" }.next_element.text.squish

  it "is a line of its own, not a setting, and says what choosing others opens, and that it restarts" do
    installed!
    tab
    expect([ line.at_css("small").text, line.at_css("a")["href"] ]).to eq([ "Apps on db-1", instance_path(db, tab: "postgres", dialog: "who") ])
    expect(hosts).to eq("postgresPort 5432, from containers on the Docker network postgres_postgres_net")
    tab(edit: "postgres")
    expect(page.at_css("#service_dialog").text).not_to include("Who uses it")
    tab(dialog: "who")
    dialog = page.at_css("#pg_dialog")
    expect(dialog.at_css("h2").text).to eq("Who uses PostgreSQL on db-1?")
    expect(dialog.css(".svc-opt").map { _1.text.squish }).to eq([ "Apps on db-1No other instance can connect.", "Apps on other instances tooOpens port 5432 to payments' protected instances, and to db-1's own rail." ])
    expect(dialog.at_css("input[checked]")["id"]).to eq("postgres_use_own")
    expect(dialog.at_css(".svc-callout").text).to eq("PostgreSQL restarts. Its apps lose their connection for some seconds.")
    post who_uses_postgres_instance_path(db), params: { postgres_use: { to: "other_instances" } }
    change = ChangeRequest.last
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to eq("Changing who uses PostgreSQL on db-1. It needs your approval once it is ready.")
    tab
    expect(line.at_css("button")).to be_key("disabled")
    expect(line.at_css("small").text).to eq("Apps on other instances too, once change ##{change.id} is done")
    tab(dialog: "who")
    expect(page.at_css("#pg_dialog").text).to include("Review change ##{change.id}")
    expect(page.at_css("#pg_dialog button[type=submit]")).to be_key("disabled")
    get change_request_path(change)
    expect(page.at_css("h1").text).to eq("Let other instances use PostgreSQL on db-1")
    change.update_columns(state: "waiting_for_approval", plan_hash: "a" * 64, head_sha: "b" * 40)
    get change_request_path(change)
    expect(page.at_css("#change_reach")).to be_nil # its own rows say it
  end

  # The review of #745.
  it "says that one which stopped after its merge isn't done, with no Reject, and lets it be tried again or taken back" do
    installed!
    change = PostgresUse.new(instance: db, to: "other_instances").submit!(actor: operator)
    change.update_columns(state: "waiting_for_approval", merge_sha: "e" * 40, merged_at: Time.current, plan_hash: "a" * 64, head_sha: "b" * 40, reach: change.reach.merge("opened_at" => "x"))
    get change_request_path(change)
    expect(page.at_css("#reach_started").text).to eq("It has started, so it can't be rejected.")
    expect(page.css("button").map(&:text)).not_to include("Reject")
    post reject_change_request_path(change)
    expect(change.reload.state).to eq("waiting_for_approval")
    change.update_columns(state: "failed", failure: "Ansible didn't finish")
    get change_request_path(change)
    expect(page.css("button").map(&:text)).not_to include("Reject")
    tab
    expect(line.at_css("small").text).to eq("Apps on other instances too, once change ##{change.id} is done")
    expect(hosts).not_to include("db-1.example.net")
    expect(line.at_css("a.bs")["href"]).to eq(instance_path(db, tab: "postgres", dialog: "who"))
    tab(dialog: "who")
    expect(page.css("#pg_dialog input[type=radio]").map { [ _1["id"], _1.key?("checked"), _1.key?("disabled") ] }).to eq([ [ "postgres_use_own", true, false ], [ "postgres_use_others", false, true ] ])
    expect(page.at_css("#postgres_use_others").parent.text).to include("Try change ##{change.id} again.")
    post who_uses_postgres_instance_path(db), params: { postgres_use: { to: "" } }
    back = ChangeRequest.last
    expect(change.reload.superseded_by).to eq(back)
    get change_request_path(change)
    expect(page.at_css("#change_replaced p").text.squish).to end_with("Stop other instances using PostgreSQL on db-1, change ##{back.id}, takes its place once it is applied.")
    back.failed!(from: "proposing", message: "GitHub didn't answer", final: true)
    get change_request_path(change)
    expect(page.at_css("#change_replaced")).to be_nil
    expect(page.css("button, a").map { _1.text.squish }).to include("Try again")
    change.reload.end_off_main!(actor: operator, rules_off: true)
    get change_request_path(change)
    expect(page.at_css("#change_replaced").text.squish).to eq("Main no longer has it, so it ended. Nothing more was done.")
  end

  it "shows a close that has no pull request, as main has it already, and doesn't let it be rejected" do
    db.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
    rules_on_main!(payments, vms: { "db-1" => { "host" => "db-1.example.net", "rail" => "payments/private", "ports" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } }, openings: [ { "id" => "o00000a", "from" => "payments/protected", "vm" => "db-1", "port" => "postgres" } ])
    change = ExposeRequest.new(instance: db, operation: "remove", params: { name: "postgres" }).submit!(actor: operator)
    change.update_columns(state: "waiting_for_approval", merge_sha: "e" * 40, merged_at: Time.current, plan_hash: "a" * 64, head_sha: "e" * 40)
    get change_request_path(change)
    expect(response).to have_http_status(:ok)
    expect(page.at_css("#reach_started").text).to eq("It has started, so it can't be rejected.")
    post reject_change_request_path(change)
    expect(change.reload.state).to eq("waiting_for_approval")
  end

  it "isn't removed while apps on other instances use it" do
    installed!(had.merge("used_by" => "other_instances"))
    tab(remove: "postgres")
    expect(page.at_css("#used_by_others").text).to eq("Apps on other instances use it. Change who uses it first. Who uses it")
    expect(page.at_css("#used_by_others a")["href"]).to eq(instance_path(db, tab: "postgres", dialog: "who"))
    expect(page.at_css("#service_dialog button[type=submit]")).to be_key("disabled")
    post remove_service_instance_path(db), params: { services_request: { service: "postgres" }, confirm_name: "db-1" }
    expect(page.at_css("[role=alert]").text).to include("Apps on other instances use it. Change who uses it first.")
    expect(ChangeRequest.where(kind: "services")).to be_empty
  end

  it "says both hosts once others use it, and takes it back" do
    installed!(had.merge("used_by" => "other_instances", "kamal_network" => "kamal", "kamal_subnet" => "172.30.5.0/24"))
    tab
    expect(line.at_css("small").text).to eq("Apps on other instances too")
    expect(hosts).to eq("db-1.example.netPort 5432, from other instancespostgresPort 5432, from containers on the Docker network kamal")
    post who_uses_postgres_instance_path(db), params: { postgres_use: { to: "" } }
    expect(ChangeRequest.last.files.first.dig("services", "services", "postgres")).not_to have_key("used_by")
  end

  it "keeps it open while another tenant's rule uses its port, with that rule in the choice's place" do
    installed!(had.merge("used_by" => "other_instances"))
    new_tenant!("lab")
    db.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
    rules_on_main!(payments, vms: { "db-1" => { "host" => "db-1.example.net", "rail" => "payments/private", "ports" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } },
                             rules: [ { "id" => "r00000a", "from" => "tenant", "source" => "lab", "targets" => [ { "id" => "t00000a", "vm" => "db-1", "port" => "postgres" } ] } ])
    tab(dialog: "who")
    own = page.at_css("#postgres_use_own")
    expect([ own.key?("disabled"), own.parent.text.squish, own.parent.at_css("a")["href"] ]).to eq([ true, "Apps on db-1Tenant lab's rule uses its port. Remove it there first.", tenant_path("payments", tab: "access", drawer: "edit", rule: "r00000a") ])
    expect(page.at_css("#pg_dialog button[type=submit]")).to be_key("disabled")
    post who_uses_postgres_instance_path(db), params: { postgres_use: { to: "" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#pg_dialog [role=alert]").text).to eq("Nothing was opened. Tenant lab's rule uses its port. Remove it there first.")
    expect(ChangeRequest.where(kind: "services")).to be_empty
  end

  it "is never offered on the console's own instance, nor opened there by a request that is posted anyway" do
    console = on_rail!(railed_tenant!("op-works", "protected"), "console", "protected")
    console_vm_in!("op-works")
    installed!(had.merge("kamal_network" => "kamal", "kamal_subnet" => "172.30.5.0/24"), on: console)
    tab(console)
    expect(line).to be_nil
    tab(console, dialog: "who")
    expect(page.at_css("#pg_dialog").text).to include("Only apps on console can use it.")
    expect(page.css("#pg_dialog input[type=radio]")).to be_empty
    post who_uses_postgres_instance_path(console), params: { postgres_use: { to: "other_instances" } }
    expect(page.at_css("#pg_dialog [role=alert]").text).to eq("Nothing was opened. Only apps on console can use its PostgreSQL.")
    post who_uses_postgres_instance_path(db), params: { postgres_use: { to: "everyone" } }
    expect(flash[:alert]).to eq("Choose who uses it.")
    post who_uses_postgres_instance_path(db)
    expect(flash[:alert]).to eq("Choose who uses it.")
    expect(ChangeRequest.where(kind: "services")).to be_empty
  end

  describe "at its install" do
    let(:totp) { enrol_second_factor(operator).first }

    def dialog(instance) = get(instance_path(instance, tab: "services", install: "postgres"))

    def chosen = page.at_css("#postgres_use input[checked]")["id"]

    def install(instance, inputs, **more)
      post install_service_instance_path(instance), params: { services_request: { service: "postgres", inputs: { postgres: { app_user: "pay", app_databases: "pay_production", app_password_choice: "saved", app_password: "PAY_DB_PASSWORD", **inputs } }, backups: { method: "none" } }, **more }
    end

    it "has other instances chosen at first on a private rail with one in front, and this one elsewhere" do
      dialog(db)
      expect(page.at_css("#postgres_use legend").text).to eq("Who uses it?")
      expect(page.css("#postgres_use .svc-opt").map { _1.text.squish }).to eq([ "Apps on db-1No other instance can connect.", "Apps on other instances tooOpens port 5432 to payments' protected instances, and to db-1's own rail." ])
      expect(chosen).to eq("postgres_use_others")
      expect(page.at_css("#service_dialog").text).not_to include("restarts")
      dialog(on_rail!(payments, "app-1", "protected"))
      expect(chosen).to eq("postgres_use_own")
      dialog(on_rail!(railed_tenant!("alone", "private"), "db-2", "private"))
      expect(chosen).to eq("postgres_use_own")
      legacy = Instance.create!(tenant: "legacy/fleet", name: "old", address: "module.old", in_git: true, in_state: true, dns_name: "old.example.net", family: "debian13")
      dialog(legacy)
      expect(page.at_css("#postgres_use")).to be_nil
      install(legacy, { used_by: "other_instances" })
      expect(page.at_css("[role=alert]").text).to include("Only apps on old can use its PostgreSQL.")
    end

    it "opens its port in the same change as what it must reach, in one file, and restarts nothing" do
      db.update!(family: "debian13")
      OpnsenseAlias.create!(name: "Docker_Hub", alias_type: "host", seen_at: Time.current)
      install(db, { used_by: "other_instances" })
      expect(page.at_css("[role=alert]")).to be_nil
      change = ChangeRequest.sole
      expect(change.files.first.dig("services", "services", "postgres", "used_by")).to eq("other_instances")
      expect(change.reach).to include("rules" => [ include("opening" => true, "from" => "payments/protected") ], "port" => include("operation" => "expose", "front" => "payments/protected"))
      change.update_columns(state: "rejected")
      post install_service_instance_path(db), params: { services_request: { service: "postgres", inputs: { postgres: { app_user: "pay", app_databases: "pay_production", app_password_choice: "saved", app_password: "PAY_DB_PASSWORD", used_by: "other_instances" } }, backups: { method: "none" },
                                                                            reach: { "docker-hub-443-tcp" => { "on" => "1" } } } }
      change = ChangeRequest.last
      expect(change.recorded_paths).to eq([ "tf-config/tenants/payments/instance_db-1.services.yml", "tf-config/projects/network/access_tenant_payments.tf" ])
      expect(change.reach["rules"].map { _1["alias"] || _1["port"] }).to eq(%w[Docker_Hub postgres])
      expect(change.files.last.dig("tenant_access", "state").then { [ _1["egress"].size, _1["openings"].size ] }).to eq([ 1, 1 ])
      # Merged and stopped, only it applies what the install must reach; once that is there, taking it back may end it.
      stopped = change.dup.tap { _1.assign_attributes(state: "failed", merge_sha: "e" * 40) }
      expect([ stopped.use_to_take_back?, stopped.merged_reject_refusal.present?, stopped.tap { _1.reach = change.reach.merge("opened_at" => "x") }.use_to_take_back? ]).to eq([ false, true, true ])
      facts = Runs::ChangeSummary::ServiceRules::Facts.new(before: {}, after: change.files.first.dig("services", "services"), catalog: StoredCatalog.catalog, recaps: [])
      rows = Runs::ChangeSummary.for(change, nil, services: facts)["rows"]
      expect(rows.map { [ _1["label"], _1["value"] ] }).to eq([ %w[Installs Docker], %w[Installs PostgreSQL], [ "PostgreSQL", "Apps on other instances can use it" ], [ "Can reach it", "payments' protected rail" ], [ "Also", "db-1's own rail" ] ])
      expect(rows.second["lines"].join).not_to include("Who uses it")
      # Ended with what it must reach applied, and no rail in front: its port alone is said.
      db.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
      stopped.reach = change.reach.merge("rules" => change.reach["rules"].first(1), "opened_at" => "x")
      expect(PostgresUse.stays(stopped)).to eq("db-1 still exposes 5432: stop exposing it on its Overview.")
    end

    it "leaves it to its own instance's apps when that is chosen, or a page from before says nothing" do
      install(db, { used_by: "" })
      expect(ChangeRequest.sole.reach).to be_nil
      ChangeRequest.sole.update_columns(state: "rejected")
      install(db, {})
      expect(ChangeRequest.last.files.first.dig("services", "services", "postgres")).not_to have_key("used_by")
    end

    it "shows what was chosen again when it is refused, and gives both hosts with a password it makes" do
      totp
      install(db, { used_by: "other_instances", app_user: "postgres" })
      expect(page.at_css("[role=alert]").text).to include("Its application user is PostgreSQL's superuser, which can't connect from other instances.")
      expect(chosen).to eq("postgres_use_others")
      install(db, { used_by: "other_instances", app_password_choice: "make", app_password: "" }, second_factor_code: totp_code(totp))
      hosts = page.css("#made_password dd").first.text.squish
      expect(hosts).to eq("db-1.example.net, port 5432From other instancespostgres, port 5432 On db-1, from containers on the Docker network postgres_postgres_net")
    end
  end

  describe "on Request instance" do
    let(:id) { SecureRandom.uuid }
    def draft = InstanceDraft.find(id)
    let(:totp) { enrol_second_factor(operator).first }

    def press(step, form = {}) = post(vm_request_step_path(id, step), params: { vm_request: form.presence, revision: InstanceDraft.find_by(id:)&.revision }.compact)

    before do
      allow(Rails.configuration.x.console).to receive(:[]).and_call_original
      allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ label: "debian13-2026-w50", ovf_path: "/rails/storage/images/debian13-2026-w50.ova" })
      HostCapacity.create!(vcpus: 16, memory_gb: 64, disk_gb: 1000, set_by_label: "jane@example.com")
      vm_access!
      cloudflare_checked!("example.net")
      payments
    end

    def on_services(rail)
      press("instance", { family: "debian13", name: "db-9", tenant: "payments", rail:, dns_zone: "example.net", size: "custom", vcpus: "1", memory_gb: "2", disk_gb: "40" })
      press("volumes")
      get vm_request_step_path(id, "services")
    end

    def sent(**inputs) = press("services", { shown: "1", selected: { postgres: "1" }, inputs: { postgres: { app_user: "pay", app_databases: "pay_production", app_password_choice: "saved", app_password: "PAY_DB_PASSWORD", **inputs } }, backups: { choice: "none" } })

    it "is chosen on its card as its rail has it, and is on Review" do
      on_services("private")
      expect(page.at_css("#vm_request_postgres_use input[checked]")["id"]).to eq("vm_request_postgres_use_others")
      expect(page.css("#vm_request_postgres_use .svc-opt").map { _1.text.squish }).to eq([ "Apps on db-9No other instance can connect.", "Apps on other instances tooOpens port 5432 to payments' protected instances, and to db-9's own rail." ])
      sent(used_by: "")
      expect(draft.request.services["postgres"]).not_to have_key("used_by")
      get vm_request_step_path(id, "review")
      expect(page.text).to include("Only apps on db-9 can use it")
      sent(used_by: "other_instances")
      get vm_request_step_path(id, "review")
      expect(page.text).to include("Apps on other instances can use it. Opens port 5432 to payments' protected instances, and to db-9's own rail")
      files, reach = draft.request.change_rules
      expect(files.sole.dig("tenant_access", "state", "openings").sole).to include("vm" => "db-9", "from" => "payments/protected")
      expect(reach["port"]).to eq("operation" => "expose", "vm" => "db-9", "name" => "postgres", "ports" => [ "5432" ], "protocol" => "TCP", "front" => "payments/protected")
      sent(used_by: "other_instances", app_user: "postgres")
      expect(draft.request.tap(&:validate).errors.full_messages.join).to include("PostgreSQL's superuser can't connect from other instances: choose another application user")
      on_services("protected")
      expect(page.at_css("#vm_request_postgres_use input[checked]")["id"]).to eq("vm_request_postgres_use_others") # as it was chosen
      expect(draft.request.change_rules.last["rules"]).to be_empty
    end

    it "keeps what a request made again had" do
      write = { "write" => { "name" => "db-8", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "dns_zone" => "example.net", "image_ovf" => "/x.ova" } }
      asked = ->(postgres) { InstanceDraft.asked_by(ChangeRequest.new(root: "payments", kind: "request", files: [ write, { "services" => { "name" => "db-8", "services" => { "docker" => {}, "postgres" => postgres } } } ])).dig("services", "inputs", "postgres", "used_by") }
      expect([ asked.(had), asked.(had.merge("used_by" => "other_instances")) ]).to eq([ "", "other_instances" ])
    end
  end
end
