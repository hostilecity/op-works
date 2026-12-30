require "rails_helper"

# "Who uses it" on the PostgreSQL tab (POSTGRES-LISTEN; mockups listen-tab.html, listen-change.html, listen-approve.html).
RSpec.describe "Who uses PostgreSQL", :signed_in, type: :request do
  let(:operator) { create(:operator) }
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
end
