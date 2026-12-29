require "rails_helper"

# PostgreSQL's password made by the console (MADE-PASSWORD, FR-4.3, AC-4.3; mockups password-*.html), from an instance's
# Services tab and from Request instance: shown once, in the answer to the post, and nowhere else.
RSpec.describe "A password the console makes", :signed_in, type: :request do
  let!(:tenant) { new_tenant!("shop", posture: "public", root_written: true) }
  let!(:db) { Instance.create!(tenant: "shop", name: "db-1", address: "module.db-1", in_git: true, in_state: true, power_state: "on", family: "debian13") }
  let(:totp) { enrol_second_factor(operator).first }
  let(:typed) { { app_user: "shop", app_databases: "shop_production", app_password_choice: "make" } }

  before do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "c" * 40)
    totp
  end

  def page = Nokogiri::HTML(response.body)

  def shown = page.at_css("#made_password_value")&.text

  def install(inputs = typed, instance: db, **extra)
    post install_service_instance_path(instance), params: { services_request: { service: "postgres", inputs: { postgres: inputs }, backups: { method: "none" } }, **extra }
  end

  def with_code = { second_factor_code: totp_code(totp) }

  # Everything the console keeps, as it is stored.
  def kept
    tables = ActiveRecord::Base.connection.tables
    tables.map { ActiveRecord::Base.connection.select_rows("SELECT t::text FROM #{ActiveRecord::Base.connection.quote_table_name(_1)} t") }.to_s
  end

  describe "at an install" do
    it "is chosen at first, with a saved secret from a list once there is one" do
      get instance_path(db, tab: "services", install: "postgres")
      expect(page.css(".pw-choice b").map(&:text)).to eq([ "Make one" ])
      ServiceSecret.put!(name: "SHOP_DB", value: "one that is saved", actor: operator)
      get instance_path(db, tab: "services", install: "postgres")
      expect(page.css(".pw-choice b").map(&:text)).to eq([ "Make one", "Use a saved secret" ])
      expect(page.at_css(".pw-choice input[checked]")["value"]).to eq("make")
      expect(page.css(".pw-choice option").map(&:text)).to eq([ "Choose one", "SHOP_DB" ])
      expect(page.at_css("#service_dialog form")["data-second-factor"]).to eq("true")
      get instance_path(db, tab: "services", install: "docker")
      expect(page.at_css("#service_dialog form")["data-second-factor"]).to be_nil

      install({ **typed, app_password_choice: "saved", app_password: "" })
      expect(page.at_css("[role=alert]").text).to include("Postgres.app_password is required")
      expect(page.at_css(".pw-choice input[checked]")["value"]).to eq("saved")
      install({ **typed, app_password_choice: "saved", app_password: "SHOP_DB" }) # asks for no code: it saves nothing
      expect(response).to redirect_to(change_request_path(ChangeRequest.sole))
      expect(ChangeRequest.sole.files.first.dig("services", "services", "postgres", "app_password")).to eq("secret" => "SHOP_DB")
    end

    it "asks for a code, once it would go through, and does nothing until it has one" do
      install({ **typed, app_user: "No Good" })
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css(".pw-choice input[checked]")["value"]).to eq("make")
      install
      expect(response).to have_http_status(:forbidden)
      expect(page.text).to include("make a password for PostgreSQL")
      expect(page.css("main form input[type=hidden]").map { [ _1["name"], _1["value"] ] }).to include([ "services_request[inputs][postgres][app_password_choice]", "make" ], [ "services_request[service]", "postgres" ])
      expect([ ServiceSecret.count, ChangeRequest.count ]).to eq([ 0, 0 ])
    end

    it "is shown once, over its change, and is nowhere else" do
      log = captured_log { install(**with_code) }
      change = ChangeRequest.sole
      expect(response).to have_http_status(:ok)
      password = shown
      expect(password).to match(/\A[A-Za-z0-9]{32}\z/)
      expect(response.body.scan(password).size).to eq(1)
      expect(page.css("#made_password dd").map(&:text)).to match([ start_with("postgres, port 5432"), "shop", "shop_production", "SHOP_DB_PASSWORD" ])
      expect(page.at_css("#made_password_from").text).to eq("Only from containers on db-1, on the Docker network postgres_postgres_net")
      expect(page.at_css("#made_password_done")["href"]).to eq(change_request_path(change))
      expect(page.at_css("h1").text).to eq("Install PostgreSQL on db-1")
      expect(change.files.first.dig("services", "services", "postgres", "app_password")).to eq("secret" => "SHOP_DB_PASSWORD")
      expect(ServiceSecret.sole.value).to eq(password) # what the worker will give the instance

      expect(response.headers["Cache-Control"]).to eq("no-store")
      expect(page.at_css("meta[name=turbo-cache-control]")["content"]).to eq("no-cache")
      expect(page.css("main turbo-cable-stream-source")).to be_empty # no refresh takes it away
      expect([ log, kept, session.to_h.to_s, flash.to_h.to_s, response.headers.to_h.except("Content-Length").to_s, cookies.to_hash.to_s ].join).not_to include(password)

      get change_request_path(change)
      expect(response.body).not_to include(password)
      expect(page.at_css("#made_password")).to be_nil
      install(second_factor_code: nil) # the same post again: a reload without the script, or a second tab
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("[role=alert]").text).to include("Change ##{change.id} for db-1's services is still open")
      expect([ shown, ServiceSecret.count, ChangeRequest.count ]).to eq([ nil, 1, 1 ])
    end

    # The role publishes no port without a setting that no install here has, so no other instance reaches it: its hostname is never
    # offered as the host.
    it "says where the app reaches the database, as the role sets it up" do
      db.update!(dns_name: "db-1.example.net")
      install({ **typed, kamal_network: "kamal", kamal_subnet: "172.30.5.0/24" }, **with_code)
      expect(page.at_css("#made_password_from").text).to eq("Only from containers on db-1, on the Docker network kamal")
      expect(page.at_css("#made_password").text).not_to include("db-1.example.net")
      compose = YAML.safe_load(Rails.root.join("../ansible/roles/postgres/templates/postgres-compose.yml.j2").read.sub(/^\{% if postgres_used_by is defined [^\n]*%\}\n.*?^\{% endif %\}\n/m, "").gsub(/^\{%.*%\}\n/, "").gsub(/\{\{.*?\}\}/, "x"))
      expect(compose.dig("services", "postgres")).to include("container_name" => MadePassword::HOST)
      expect(compose.dig("services", "postgres").keys).not_to include("ports", "network_mode")
      expect(compose["networks"].keys).to include("postgres_net") # postgres_ before it: the project's name
      expect(Rails.root.join("../ansible/roles/postgres/tasks/main.yml").read).to include("project_name: postgres\n")
    end

    it "makes none without this request's own code, should the check ever be missed" do
      allow_any_instance_of(InstancesController).to receive(:require_second_factor!)
      install
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("[role=alert]").text).to include("making a password needs your authenticator code")
      expect([ shown, ServiceSecret.count, ChangeRequest.count ]).to eq([ nil, 0, 0 ])
    end

    it "never takes a name that only an open change has, and Settings says who uses it" do
      install(**with_code)
      change = ChangeRequest.sole
      other = Instance.create!(tenant: "shop", name: "db-2", address: "module.db-2", in_git: true, in_state: true, power_state: "on", family: "debian13")
      get service_secrets_path
      expect(page.at_css("#secret_SHOP_DB_PASSWORD .ce").text.squish).to eq("Used by db-1 (change ##{change.id})")
      ServiceSecret.sole.remove!(actor: operator)
      install(instance: other)
      expect(ServiceSecret.sole.name).to eq("SHOP_DB_PASSWORD_2")
      get service_secrets_path
      expect(page.at_css("#secret_SHOP_DB_PASSWORD").text.squish).to include("db-1 (change ##{change.id})", "Not set")
      InstanceService.create!(tenant: "shop", name: "db-1", state: "generated", services: change.files.first.dig("services", "services"), commit_sha: "a" * 40, synced_at: Time.current)
      change.update_columns(state: "failed", merge_sha: "b" * 40)
      expect(ServiceSecret.users["SHOP_DB_PASSWORD"]).to eq([ "db-1" ]) # once, by what main has
      InstanceService.delete_all
      expect(ServiceSecret.users["SHOP_DB_PASSWORD"]).to eq([ "db-1 (change ##{change.id})" ]) # Try again needs it
      change.update_columns(merge_sha: nil)
      expect(ServiceSecret.users).not_to have_key("SHOP_DB_PASSWORD") # nothing can try it again
    end

    it "keeps no secret when the change can't be opened after all, such as when another tab was first" do
      allow(ChangeRequest).to receive(:propose!).and_raise(ActiveRecord::RecordNotUnique)
      install(**with_code)
      expect(response).to have_http_status(:unprocessable_content)
      expect([ shown, ServiceSecret.count, AuditEvent.where(action: "service_secret.set").count ]).to eq([ nil, 0, 0 ])
      expect(page.at_css(".pw-choice input[checked]")["value"]).to eq("make")
    end

    it "gives two instances whose apps have the same user a password each, and keeps a rejected change's secret, unused" do
      install(**with_code)
      first = shown
      other = Instance.create!(tenant: "shop", name: "db-2", address: "module.db-2", in_git: true, in_state: true, power_state: "on", family: "debian13")
      install(instance: other)
      expect(shown).not_to eq(first)
      expect(ChangeRequest.order(:id).map { _1.files.first.dig("services", "services", "postgres", "app_password", "secret") }).to eq(%w[SHOP_DB_PASSWORD SHOP_DB_PASSWORD_2])
      ChangeRequest.first.update_columns(state: "rejected")
      get service_secrets_path
      expect(page.at_css("#secret_SHOP_DB_PASSWORD").text.squish).to include("No instance's services", "Set", "Remove") # rejected: nothing has it any more
      expect(response.body).not_to include(first)
    end
  end

  describe "on Request instance" do
    let(:id) { SecureRandom.uuid }
    let(:draft) { InstanceDraft.find(id) }

    before do
      allow(Rails.configuration.x.console).to receive(:[]).and_call_original
      allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ label: "debian13-2026-w50", ovf_path: "/rails/storage/images/debian13-2026-w50.ova" })
      HostCapacity.create!(vcpus: 16, memory_gb: 64, disk_gb: 1000, set_by_label: "jane@example.com")
      vm_access!
      cloudflare_checked!("example.net")
      press("instance", { family: "debian13", name: "db-9", tenant: "shop", dns_zone: "example.net", size: "custom", vcpus: "1", memory_gb: "2", disk_gb: "40" })
      press("volumes")
    end

    def press(step, form = {}, **extra)
      patch_params = { vm_request: form.presence, revision: InstanceDraft.find_by(id:)&.revision, **extra }.compact
      post vm_request_step_path(id, step), params: patch_params
    end

    def services(inputs) = { shown: "1", selected: { postgres: "1" }, inputs: { postgres: inputs }, backups: { choice: "none" } }

    def review
      draft.update_columns(form: { "deploy_key" => "none", **draft.form })
      get vm_request_step_path(id, "review")
      page.at_css("input[name=seen]")["value"]
    end

    it "makes it when Review is sent, never before, and shows it once" do
      get vm_request_step_path(id, "services")
      expect(page.at_css("#card_postgres .pw-choice input[checked]")["value"]).to eq("make")
      press("services", services(typed))
      expect(draft.form.dig("inputs", "postgres")).to include("app_password" => "make")
      seen = review
      expect(page.css("#review_postgres .t span").map(&:text)).to include("Password made for you, shown once")
      expect(page.at_css("#request_step")["data-second-factor"]).to eq("true")
      expect(ServiceSecret.count).to eq(0)

      press("review", seen: "another page's") # refused, so no code is asked for
      expect(response).to redirect_to(vm_request_step_path(id, "review"))
      press("review", seen:)
      expect(response).to have_http_status(:forbidden)
      expect(page.css("main form input[type=hidden]").map { _1["name"] }).to include("seen", "revision")
      press("review", go: "services") # going back needs none
      expect(response).to redirect_to(vm_request_step_path(id, "services"))

      ServiceSecret.put!(name: "SHOP_DB_PASSWORD", value: "one saved meanwhile", actor: operator) # which changes nothing Review says
      press("review", seen:, **with_code)
      change = ChangeRequest.sole
      password = shown
      expect(password).to match(/\A[A-Za-z0-9]{32}\z/)
      expect(change.services_file.dig("services", "postgres", "app_password")).to eq("secret" => "SHOP_DB_PASSWORD_2")
      expect(ServiceSecret.find_by!(name: "SHOP_DB_PASSWORD_2").value).to eq(password)
      expect([ kept, session.to_h.to_s ].join).not_to include(password)
      press("review", seen:) # sent twice
      expect(response).to redirect_to(change_request_path(change))
      get vm_request_step_path(id, "review")
      expect([ response.body.include?(password), ServiceSecret.count ]).to eq([ false, 2 ])
    end

    it "asks for the code whatever button the post names, and makes none without it" do
      press("services", services(typed))
      seen = review
      InstanceDraft.find(id).update_columns(reached: 2) # Review isn't reached: as after a step was changed
      [ "bogus", "review", "constructor", "" ].each do |go|
        press("review", seen:, go:)
        expect(response).to have_http_status(:forbidden), go
      end
      press("review", seen:, free_tenant: "1")
      expect(response).to have_http_status(:forbidden)
      InstanceDraft.find(id).update_columns(reached: 3)
      allow_any_instance_of(VmRequestsController).to receive(:require_second_factor!) # and should the check ever be missed
      press("review", seen:, go: "bogus")
      expect(response).to redirect_to(vm_request_step_path(id, "review"))
      follow_redirect!
      expect(page.text).to include("making a password needs your authenticator code")
      expect([ ServiceSecret.count, ChangeRequest.count ]).to eq([ 0, 0 ])
    end

    it "carries the deploy key Review showed through the code's own page, and spends no password on another" do
      press("services", services(typed))
      draft.update_columns(form: draft.form.merge("deploy_key" => { "public_key" => public_key, "by" => "jane@example.com", "at" => "2026-12-28T15:30:00Z" }))
      seen = review
      press("review", seen:, deploy_key: console_key)
      expect(page.css("main form input[type=hidden]").to_h { [ _1["name"], _1["value"] ] }).to include("deploy_key" => console_key)
      press("review", seen:, deploy_key: "", **with_code)
      expect([ response.status, ServiceSecret.count, ChangeRequest.count ]).to eq([ 302, 0, 0 ])
      travel 31.seconds
      press("review", seen:, deploy_key: console_key, **with_code)
      expect(shown).to match(/\A[A-Za-z0-9]{32}\z/)
      expect(ChangeRequest.sole.files).to include("deploy_key" => { "tenant" => "shop", "name" => ChangeRequest.sole.instance_name, "public_key" => public_key, "by" => "jane@example.com", "at" => "2026-12-28T15:30:00Z" })
    end

    it "takes a saved secret as before, with no code" do
      ServiceSecret.put!(name: "SHOP_DB", value: "one that is saved", actor: operator)
      press("services", services({ **typed, app_password_choice: "saved", app_password: "" }))
      get vm_request_step_path(id, "services")
      expect(page.at_css("#vm_request_inputs_postgres_app_password_error").text.squish).to eq("Application user's password is required")
      expect(page.at_css("#card_postgres .pw-choice input[checked]")["value"]).to eq("saved")
      press("services", services({ **typed, app_password_choice: "saved", app_password: "SHOP_DB" }))
      seen = review
      expect(page.at_css("#request_step")["data-second-factor"]).to be_nil
      press("review", seen:)
      expect(response).to redirect_to(change_request_path(ChangeRequest.sole))
    end
  end
end
