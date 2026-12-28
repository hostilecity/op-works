require "rails_helper"

# A VM's Services tab as a marketplace (SERVICES-MARKETPLACE, FR-4.1, FR-4.2; mockups services-v3-*.html): cards with
# search, filter and categories; Install, Edit and Remove each open a change of the services file; a tab per service on
# main and applied; and the states of an open change, a first install and a failed apply.
RSpec.describe "Services marketplace", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  # A tenant's own root, not a legacy one: legacy tenants are going (owner, 2026-12-16).
  let!(:tenant) { new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true) }
  let!(:fleet) { Instance.create!(tenant: "fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, power_state: "on", family: "debian13") }
  let!(:sandbox) { Instance.create!(tenant: "fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, power_state: "on", family: "debian13") }
  let(:postgres) { { "app_user" => "cmdb", "app_databases" => %w[cmdb_production cmdb_production_queue], "app_password" => { "secret" => "CMDB_DB" } } }
  let(:runner) { { "target" => "org:example-org", "runners" => 1, "labels" => %w[deploy], "user" => "runner" } }
  let(:runner_form) { { target: { account: "example-org", scope: "org", repository: "" }, runners: "1", labels: "deploy", user: "runner" } }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
    ServiceSecret.put!(name: "CMDB_DB", value: "the database password", actor: operator)
  end

  def page = Nokogiri::HTML(response.body)

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def record(name, services) = InstanceService.create!(tenant: "fleet", name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)

  # Each row: its title, its status, and the status's detail or, failed, the reason under it.
  def rows = page.css("li.c-sv")

  def cards = rows.map { [ _1.at_css("strong").text, _1.at_css(".stt > span:last-child").children.first.text.strip, _1.at_css(".why, .stt small")&.text.to_s ] }

  def card(title) = cards.find { _1.first == title }

  def tabs = page.css("nav.tabs a").map { _1.text.squish }

  def bucket! = Integration.transaction { Integration.for("backup_bucket").change!(settings: { bucket: "op-works-backups" }, secret: BackupBundle.credential, actor: operator) }

  def vm_access!
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }
  end

  def run!(job_type, state, parameters, summary: nil, lines: [])
    Run.create!(job_type:, parameters:, root: "fleet", state:, summary:, failure_reason: ("exit_status" if state == "failed"), **Run.starter_columns(Audit::SYSTEM)).tap do |run|
      lines.each_with_index { |text, position| RunLogLine.create!(run:, position:, stream: "out", text:) }
    end
  end

  it "shows a card per catalog service, installed first, with search, the Installed/Available filter and category chips" do
    record("fleet", "docker" => {}, "postgres" => postgres, "backup_agent" => { "method" => "pg_dump", "databases" => %w[cmdb_production], "interval" => "weekly", "at" => "03:00" })
    ServiceCheck.create!(tenant: "fleet", name: "fleet", run: run!("service_check", "succeeded", { "tenant" => "fleet", "instance" => "fleet" }), state: "in_sync",
                         changed_tasks: 0, checked_at: Time.current)
    get instance_path(fleet, tab: "services")
    dump("services-marketplace")
    expect(page.at_css("#services_heading").text).to eq("Services on fleet")
    # Backups are part of PostgreSQL: no card of their own.
    # Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE) is a card too, though generated Terraform rather than a role.
    expect(cards).to eq([ [ "Docker", "Installed", "" ], [ "PostgreSQL", "Installed", "" ], [ "Cloudflare Access", "Available", "" ],
                          [ "GitHub Actions runner", "Not offered", "Set up the GitHub integration first" ], [ "Cloudflare Tunnel", "Available", "" ], [ "Plausible", "Available", "" ],
                          [ "Fleet agent", "Available", "" ] ])
    # RUNNER-REGISTRATION-SCOPE: without a passing GitHub integration, the runner links to it.
    expect(rows[3].at_css(".stt a")["href"]).to eq(edit_integration_path("github_app"))
    expect(page.css("#services_installed, #services_available").map(&:text)).to eq(%w[Installed Available])
    expect(page.css(".segs a").map(&:text)).to eq(%w[All7 Installed2 Available5])
    expect(page.css("#services_category option").map(&:text)).to eq([ "Any category", "Runtime (1)", "Databases (1)", "Security (1)", "CI/CD (1)", "Networking (1)", "Monitoring (1)", "Agents (1)" ])
    expect(rows[1].at_css(".ce small").text).to eq("Needs Docker")
    expect(rows[0].at_css("a")["href"]).to eq(instance_path(fleet, tab: "docker"))
    github_app!
    get instance_path(fleet, tab: "services")
    expect(card("GitHub Actions runner")).to eq([ "GitHub Actions runner", "Available", "" ])
    expect(rows[3].at_css("a")["href"]).to eq(instance_path(fleet, tab: "services", install: "github_runner"))
    # A tab per service on main and applied, after Services, in the marketplace's order.
    expect(tabs).to eq(%w[Overview Services Docker PostgreSQL Disks Settings])

    get instance_path(fleet, tab: "services", q: "Postgre")
    expect(page.at_css("#services_found").text).to eq('Searching "Postgre"')
    expect(cards.map(&:first)).to eq(%w[PostgreSQL])
    get instance_path(fleet, tab: "services", show: "available", category: "ci")
    expect(cards.map(&:first)).to eq([ "GitHub Actions runner" ])
    expect(page.css(".segs a[aria-current]").map(&:text)).to eq(%w[Available1])
    expect(page.css("#services_category option[selected]").map(&:text)).to eq([ "CI/CD (1)" ])
    get instance_path(fleet, tab: "services", show: "installed", category: "ci")
    expect(page.text).to include("No service here.")
    get instance_path(fleet, tab: "services", q: "Postgre", category: "ci") # the chosen one stays chosen
    expect(page.css("#services_category option").map { [ _1.text, _1["selected"] ] }).to eq([ [ "Any category", nil ], [ "Databases (1)", nil ], [ "CI/CD (0)", "selected" ] ])
    get instance_path(fleet, tab: "services", q: "kafka")
    expect(page.text).to include('No service matches "kafka".', "Services are Ansible roles added by a reviewed pull request")
  end

  it "installs PostgreSQL with Docker and weekly pg_dump backups in one change, and says why one isn't opened" do
    record("sandbox", {})
    get instance_path(sandbox, tab: "services")
    dump("services-empty")
    expect(tabs).to eq(%w[Overview Services Disks Settings])
    expect(rows[1].at_css(".ce small").text).to eq("Needs Docker: added with it")

    get instance_path(sandbox, tab: "services", install: "postgres")
    dump("services-install")
    dialog = page.at_css("dialog#service_dialog")
    expect(dialog.at_css("#service_dialog_title").text).to eq("Install PostgreSQL on sandbox")
    whole = catalog.fetch("postgres").description # the row has its first sentence, the dialog all of it
    expect(dialog.at_css("#service_dialog_what").text).to eq(whole)
    expect(page.at_css("#service_postgres .desc").text).to eq("#{whole.split('. ').first}.")
    expect(whole).not_to eq(page.at_css("#service_postgres .desc").text)
    expect(dialog.at_css(".svc-dep").text.squish).to include("Docker is needed and isn't on sandbox.", "It is added in the same change and installed first.")
    expect(dialog.css("input[type=text], select").map { _1["name"] }).to include("services_request[inputs][postgres][app_user]", "services_request[inputs][postgres][kamal_subnet]",
                                                                                     "services_request[backups][at]", "services_request[backups][interval]")
    expect(dialog.at_css("#services_request_backups_method_pg_dump")["checked"]).to eq("checked")
    expect([ dialog.at_css("#services_request_backups_at")["value"], dialog.at_css("#services_request_backups_interval option[selected]")["value"] ]).to eq(%w[03:00 weekly])
    expect(dialog.text).not_to include("What happens")

    typed = { app_user: "cmdb", app_databases: "cmdb_production, cmdb_production_queue", app_password: "CMDB_DB" }
    post install_service_instance_path(sandbox), params: { services_request: { service: "postgres", inputs: { postgres: typed } } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("dialog#service_dialog [role=alert]").text).to include("Nothing was opened.", "Backups need the Backup bucket")
    expect(page.at_css("#services_request_inputs_postgres_app_user")["value"]).to eq("cmdb") # as typed
    post install_service_instance_path(sandbox), params: { services_request: { service: "postgres", inputs: { postgres: typed.except(:app_user) }, backups: { method: "none" } } }
    expect(page.text).to include("Postgres.app_user is required")
    expect(page.at_css("#services_request_backups_method_none")["checked"]).to eq("checked")

    post install_service_instance_path(sandbox), params: { services_request: { service: "postgres", inputs: { postgres: typed }, backups: { at: "02:00", zone: "/" } } }
    expect(response).to have_http_status(:unprocessable_content)

    bucket!
    post install_service_instance_path(sandbox), params: { services_request: { service: "postgres", inputs: { postgres: typed }, backups: { at: "02:00", zone: "/" } } }
    expect(page.text).to include("Backup_agent.zone isn't a valid time_zone")
    # The zone it was typed in goes with the time (LOCAL-TIME).
    zoned = ServicesRequest.install(instance: sandbox, service: "postgres", inputs: { "postgres" => typed.transform_keys(&:to_s) }, backups: { "at" => "02:00", "zone" => "America/New_York" })
    expect(zoned.services["backup_agent"]).to include("at" => "02:00", "zone" => "America/New_York")
    post install_service_instance_path(sandbox), params: { services_request: { service: "postgres", inputs: { postgres: typed } } }
    change = ChangeRequest.last
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to eq("Install PostgreSQL on sandbox in fleet. It needs your approval once it is ready.")
    expect(change).to have_attributes(kind: "services", title: "Install PostgreSQL on sandbox in fleet", target_path: "tf-config/tenants/fleet/instance_sandbox.services.yml")
    expect(change.checks_main?).to be(false) # a ServicesRequest change writes its file: never Check and approve's
    expect(ChangeRequest.checking_main).to be_empty
    expect(change.files.sole.dig("services", "services")).to eq(
      "docker" => {}, "postgres" => postgres,
      "backup_agent" => { "method" => "pg_dump", "databases" => %w[cmdb_production], "at" => "03:00", "interval" => "weekly" }
    )

    get instance_path(sandbox, tab: "services")
    expect(cards.first(2)).to eq([ [ "Docker", "Installing", "Change ##{change.id} is being opened" ], [ "PostgreSQL", "Installing", "Change ##{change.id} is being opened" ] ])
    expect(rows[0].at_css("a")["href"]).to eq(change_request_path(change))
    get instance_path(sandbox, tab: "services", install: "github_runner")
    expect(page.at_css("dialog#service_dialog .svc-callout").text).to include("Change ##{change.id} for sandbox's services is still open.")
    expect(page.at_css("dialog#service_dialog button[type=submit]")["disabled"]).to eq("disabled")
    expect(page.at_css("dialog#service_dialog").text).to include("Runners")
  end

  # RUNNER-DOCKER-OPTIONAL (#296): the runner needs no Docker, so the marketplace doesn't add it.
  it "installs the GitHub runner alone, without adding Docker" do
    github_app!(actor: operator)
    record("sandbox", {})
    get instance_path(sandbox, tab: "services")
    runner_card = rows.find { _1.at_css("strong").text == "GitHub Actions runner" }
    expect(runner_card.at_css(".ce")&.text.to_s).not_to include("Docker")
    get instance_path(sandbox, tab: "services", install: "github_runner")
    expect(page.at_css("dialog#service_dialog").text).not_to include("is needed and isn't on sandbox")
    post install_service_instance_path(sandbox), params: { services_request: { service: "github_runner", inputs: { github_runner: runner_form } } }
    change = ChangeRequest.last
    expect(change.title).to eq("Install GitHub Actions runner on sandbox in fleet")
    expect(change.files.sole.dig("services", "services")).to eq("github_runner" => runner)
  end

  it "installs a service without backups, and refuses one already there, one with no card, or one the catalog hasn't got" do
    github_app!(actor: operator)
    record("fleet", "docker" => {})
    post install_service_instance_path(fleet), params: { services_request: { service: "github_runner", inputs: { github_runner: runner_form } } }
    expect(ChangeRequest.last.files.sole.dig("services", "services")).to eq("docker" => {}, "github_runner" => runner)
    ChangeRequest.last.update!(state: "rejected")

    post install_service_instance_path(fleet), params: { services_request: { service: "docker" } }
    expect(page.at_css("[role=alert]").text).to include("Docker is already on fleet.")
    post install_service_instance_path(fleet), params: { services_request: { service: "backup_agent" } } # part of PostgreSQL: no card of its own
    expect(page.text).to include("backup_agent isn't a service the console installs here.")
    post install_service_instance_path(fleet), params: { services_request: "x" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("main dialog")).to be_nil # no dialog for no service
    get instance_path(fleet, tab: "services", install: "backup_agent")
    expect(page.at_css("main dialog")).to be_nil # part of PostgreSQL: no card, no dialog
  end

  it "shows a service without a tab of its own kind as its settings, Remove and closed Details" do
    record("fleet", "docker" => {}, "plausible" => { "hostname" => "stats.example.net" })
    get instance_path(fleet, tab: "plausible")
    dump("services-plausible")
    settings = page.at_css("section[aria-labelledby=about_heading]")
    expect(settings.at_css("h2").text).to eq("Settings")
    expect(settings.at_css("#edit_plausible")["href"]).to eq(instance_path(fleet, tab: "plausible", edit: "plausible"))
    expect(settings.at_css("#remove_plausible.bad")["href"]).to eq(instance_path(fleet, tab: "plausible", remove: "plausible"))
    expect(settings.at_css("details:not([open]) dl").text.squish).to include("plausible, version", "Docker", "Not checked yet")
    ServiceCheck.create!(tenant: "fleet", name: "fleet", run: run!("service_check", "succeeded", { "tenant" => "fleet", "instance" => "fleet" }), state: "drifted", changed_tasks: 2, checked_at: Time.current)
    get instance_path(fleet, tab: "plausible")
    expect(page.at_css("#about_details").text).to include("Drifted: 2 tasks would change")
  end

  it "edits a service's settings from its tab, keeping the others" do
    record("fleet", "docker" => {}, "postgres" => postgres)
    get instance_path(fleet, tab: "docker")
    expect(page.at_css("#edit_docker")).to be_nil # no inputs, nothing to edit
    expect(page.at_css("#docker_kept").text.squish).to eq("Can't remove: PostgreSQL needs it")
    get instance_path(fleet, tab: "postgres", edit: "postgres")
    dump("services-edit")
    dialog = page.at_css("dialog#service_dialog")
    expect(dialog.at_css("#service_dialog_title").text).to eq("PostgreSQL's settings on fleet")
    expect(dialog.at_css("#services_request_inputs_postgres_app_databases")["value"]).to eq("cmdb_production, cmdb_production_queue")
    expect(dialog.at_css("#services_request_inputs_postgres_app_password")["value"]).to eq("CMDB_DB")
    expect(dialog.text).not_to include("Backups")

    post edit_service_instance_path(fleet), params: { services_request: { service: "postgres", inputs: { postgres: { app_user: "cmdb", app_databases: "cmdb_production", app_password: "CMDB_DB" } } } }
    change = ChangeRequest.last
    expect(change.title).to eq("Change PostgreSQL's settings on fleet in fleet")
    expect(change.files.sole.dig("services", "services")).to eq("docker" => {}, "postgres" => postgres.merge("app_databases" => %w[cmdb_production]))
    change.update!(state: "rejected")

    post edit_service_instance_path(fleet), params: { services_request: { service: "postgres", inputs: { postgres: { app_user: "Bad User" } } } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(tabs).to include(start_with("PostgreSQL"))
    expect(page.at_css("dialog#service_dialog [role=alert]").text).to include("Nothing was opened.")
    post edit_service_instance_path(fleet), params: { services_request: { service: "github_runner" } }
    expect(page.text).to include("GitHub Actions runner isn't on fleet.")
  end

  it "removes a service from its tab, refusing while another needs it, and asks for the VM's name for PostgreSQL" do
    record("fleet", "docker" => {}, "postgres" => postgres, "github_runner" => runner,
           "backup_agent" => { "method" => "pg_dump", "databases" => %w[cmdb_production], "interval" => "weekly", "at" => "03:00" })
    get instance_path(fleet, tab: "docker", remove: "docker")
    dump("services-remove-refused")
    expect(page.at_css("#service_dialog_title").text).to eq("Docker can't be removed: PostgreSQL needs it") # not the runner (RUNNER-DOCKER-OPTIONAL)
    expect(page.at_css("main dialog form")).to be_nil
    post remove_service_instance_path(fleet), params: { services_request: { service: "docker" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(ChangeRequest.count).to eq(0)

    get instance_path(fleet, tab: "postgres", remove: "postgres")
    dump("services-remove")
    dialog = page.at_css("dialog#service_dialog")
    expect(dialog.at_css("#service_dialog_title").text).to eq("Remove PostgreSQL from fleet?")
    expect(dialog.text.squish).to include("Database backups stop too.", "Backups already in the bucket stay until they expire.", "Ansible doesn't uninstall it. The container and its data")
    expect(dialog.at_css("#confirm_remove")).to be_present
    post remove_service_instance_path(fleet), params: { services_request: { service: "postgres" }, confirm_name: "wrong" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#confirm_remove_error").text).to include("type fleet exactly")
    post remove_service_instance_path(fleet), params: { services_request: { service: "postgres" }, confirm_name: "fleet" }
    change = ChangeRequest.last
    expect(change.title).to eq("Remove PostgreSQL from fleet in fleet")
    expect(change.files.sole.dig("services", "services")).to eq("docker" => {}, "github_runner" => runner)
    get instance_path(fleet, tab: "services")
    expect(cards.map { _1.first(2) }).to include([ "PostgreSQL", "Removing" ], [ "GitHub Actions runner", "Installed" ])
    get instance_path(fleet, tab: "github_runner", remove: "github_runner")
    expect(page.at_css("main dialog .svc-callout").text).to include("Change ##{change.id} for fleet's services is still open.")
    change.update!(state: "rejected")

    get instance_path(fleet, tab: "github_runner", remove: "github_runner")
    expect(page.at_css("main dialog #confirm_remove")).to be_nil # nothing stops with it
    post remove_service_instance_path(fleet), params: { services_request: { service: "github_runner" } }
    expect(ChangeRequest.last.files.sole.dig("services", "services").keys).to eq(%w[docker postgres backup_agent])
  end

  # The request that created fleet, with its services file, as its apply left it (services_plan_hash set).
  def request!(services, name: "fleet")
    write = { "name" => name, "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net",
              "image_ovf" => "/rails/storage/images/d.ova", "disk_label" => "disk0" }
    ChangeRequest.create!(root: "fleet", title: "Request #{name}", kind: "request", state: "applied", services_plan_hash: "f" * 64, **ChangeRequest.requested_by(operator),
                          files: [ { "write" => write }, { "services" => { "name" => name, "services" => services } } ])
  end

  it "shows a first install running, a failed one at its task with Edit settings and Retry, and a failed services apply with its change" do
    record("fleet", "docker" => {}, "github_runner" => runner)
    request = request!({ "docker" => {}, "github_runner" => runner })
    params = { "tenant" => "fleet", "change_request" => request.id }
    run!("service_install", "failed", { "tenant" => "fleet", "change_request" => request!({ "docker" => {} }, name: "other").id }) # another VM's: not fleet's
    running = run!("service_install", "running", params)
    get instance_path(fleet, tab: "services")
    expect([ card("Docker"), card("GitHub Actions runner") ].map { _1.first(2) }).to eq([ %w[Docker Installing], [ "GitHub Actions runner", "Installing" ] ])
    expect(rows[0].at_css("a")["href"]).to eq(run_path(running))
    expect(tabs).to eq(%w[Overview Services Disks Settings]) # no tab until it is applied

    running.update!(state: "failed", failure_reason: "error")
    run!("service_install", "failed", params, summary: "Ansible didn't finish installing fleet's services: 0 unreachable, 1 failed",
         lines: [ "TASK [docker : Install Docker] ***", "ok: [fleet-vm.example.net]", "TASK [github_runner : Register the runner] ***",
                  "fatal: [fleet-vm.example.net]: FAILED! => {\"msg\": \"token expired\"}" ])
    get instance_path(fleet, tab: "services")
    dump("services-failed")
    expect([ card("Docker"), card("GitHub Actions runner") ]).to eq([ [ "Docker", "Installed", "" ],
                                                                     [ "GitHub Actions runner", "Install failed", "Ansible stopped at \"Register the runner\": Ansible didn't finish installing fleet's services: " \
                                                                                                                   "0 unreachable, 1 failed. If a setting is wrong (an expired token, say), Edit settings opens a services change " \
                                                                                                                   "with new ones; otherwise Retry." ] ])
    runner_card = page.at_css("#service_github_runner")
    expect(runner_card.at_css(".act a")["href"]).to eq(instance_path(fleet, tab: "github_runner", edit: "github_runner"))
    expect(runner_card.at_css("form")["action"]).to eq(install_services_instance_path(fleet))
    # A failed service keeps its tab, with Edit settings and Remove.
    expect(tabs).to eq([ "Overview", "Services", "Docker", "GitHub Actions runner", "Disks", "Settings" ])
    get instance_path(fleet, tab: "github_runner")
    expect(page.at_css("#edit_github_runner")).to be_present
    expect(page.at_css("#remove_github_runner")).to be_present

    post install_services_instance_path(fleet)
    expect(flash[:alert]).to eq("Set up Instance access in Settings, Integrations first.")
    vm_access!
    expect { post install_services_instance_path(fleet) }.to change(Run, :count).by(1)
    expect(flash[:notice]).to eq("Installing fleet's services again.")
    expect(Run.last).to have_attributes(job_type: "service_install", parameters: params)
    expect { post install_services_instance_path(fleet) }.not_to change(Run, :count) # queued: nothing failed to retry
    expect(flash[:alert]).to start_with("There is no failed first install of fleet's services to retry")
    expect(Runs.install_services!(change: request, actor: operator)).to be_nil
    # Nothing to retry: a VM whose services didn't come with its request.
    record("sandbox", "docker" => {})
    post install_services_instance_path(sandbox)
    expect(flash[:alert]).to eq("There is no failed first install of sandbox's services to retry: change its services with a services change instead.")

    # A first install that couldn't reach the VM fails every service on it.
    Run.where(job_type: "service_install").where("parameters->>'change_request' = ?", request.id.to_s).delete_all
    run!("service_install", "failed", params, lines: [ "TASK [Wait for SSH] ***", "fatal: [fleet-vm.example.net]: UNREACHABLE!" ])
    get instance_path(fleet, tab: "services")
    expect([ card("Docker"), card("GitHub Actions runner") ].map { _1[1] }).to eq([ "Install failed", "Install failed" ])
    expect(card("Docker")[2]).to eq("Ansible stopped at \"Wait for SSH\": see the run. Retry runs it again.")

    # Refused because main's file or roles changed since the approval: no Retry, Check and approve instead
    # (SERVICES-CHECK-APPROVE), the only way on for Docker, which has no settings to edit.
    Run.where(job_type: "service_install").where("parameters->>'change_request' = ?", request.id.to_s).delete_all
    run!("service_install", "failed", params, lines: [ "Failed: fleet's services file or Ansible roles on main aren't the ones its request approved" ]).update!(failure_reason: "needs_approval")
    get instance_path(fleet, tab: "services")
    expect(card("GitHub Actions runner").last).to eq("Nothing was installed: main's services file or Ansible roles changed after its request was approved. Check and approve checks main as it " \
                                                     "is now and applies it once you approve; Edit settings opens a services change with new settings instead.")
    expect(card("Docker").last).to eq("Nothing was installed: main's services file or Ansible roles changed after its request was approved. Check and approve checks main as it is now and " \
                                      "applies it once you approve.")
    expect(page.css("li.c-sv form").map { _1["action"] }.uniq).to eq([ check_approve_services_instance_path(fleet) ])
    post install_services_instance_path(fleet)
    expect(flash[:alert]).to eq("There is no failed first install of fleet's services to retry: Check and approve checks main as it is now and applies it once approved.")
    # Not while another change of its services is open: that change goes on instead.
    open_change = ChangeRequest.propose!(root: "fleet", title: "Services on fleet", kind: "services", actor: operator,
                                         files: [ { "services" => { "name" => "fleet", "services" => { "docker" => {}, "github_runner" => runner.merge("labels" => %w[other]) } } } ])
    get instance_path(fleet, tab: "services")
    expect(card("Docker").last).to end_with("A services change installs it again.")
    expect(card("GitHub Actions runner").last).to end_with("Edit settings opens a services change that installs it again.")
    expect(page.css("li.c-sv form")).to be_empty
    open_change.update!(state: "rejected")

    # A services change whose apply stopped at a role's task: that service, with its change; another stop says so above.
    change = ChangeRequest.propose!(root: "fleet", title: "Services on fleet", kind: "services", actor: operator,
                                    files: [ { "services" => { "name" => "fleet", "services" => { "docker" => {}, "github_runner" => runner } } } ])
    change.update!(state: "failed")
    run!("service_apply", "failed", { "tenant" => "fleet", "change_request" => change.id }, summary: "Ansible didn't finish",
         lines: [ "TASK [github_runner : Register the runner] ***", "failed: [fleet-vm.example.net] (item=x)" ])
    get instance_path(fleet, tab: "services")
    expect(card("GitHub Actions runner")[1]).to eq("Install failed")
    expect(card("GitHub Actions runner").last).to end_with("Plan again on its change, or change its settings with Edit settings.")
    expect(page.css("#service_github_runner .act a").map { _1["href"] }).to eq([ change_request_path(change), instance_path(fleet, tab: "github_runner", edit: "github_runner") ])
    run!("service_apply", "failed", { "tenant" => "fleet", "change_request" => change.id }, summary: "the change has no approval")
    get instance_path(fleet, tab: "services")
    expect(page.css("a.ask.bad").map { _1.text.squish }).to eq([ "Change didn't finish Change services on fleet Look into it" ]) # said once
    change.update!(dismissed_at: Time.current)
    get instance_path(fleet, tab: "services")
    expect(page.at_css("a.ask.bad").text.squish).to include("The last apply of fleet's services didn't finish", "the change has no approval", "Open run")
    expect([ card("Docker"), card("GitHub Actions runner") ].map { _1[1] }).to eq(%w[Installed Installed])
    # Once a services change has applied, the request's install is no longer retried.
    change.update!(state: "applied")
    Run.where(job_type: "service_apply").delete_all
    run!("service_install", "failed", params)
    expect(ServiceMarketplace.new(fleet).retry_install?).to be(false)
  end

  # VOLUME-REBUILD (review of #359): a rebuild's install of the services again is the VM's first, whose Retry runs it again.
  it "takes the latest applied rebuild's install for the first, and retries it" do
    record("fleet", "docker" => {})
    request = request!({ "docker" => {} })
    id = next_change_id
    rebuild = ChangeRequest.create!(id:, root: "fleet", title: "Rebuild fleet", kind: "rebuild", state: "applied", services_plan_hash: "e" * 64, **ChangeRequest.requested_by(operator),
                                    files: [ { "write" => request.files.first["write"].merge("rebuild" => id.to_s) } ])
    expect(ServiceMarketplace.new(fleet).request_change).to eq(rebuild)
    run!("service_install", "failed", { "tenant" => "fleet", "change_request" => request.id }) # the request's, before the rebuild: not this VM's
    expect(ServiceMarketplace.new(fleet).retry_install?).to be(false)
    run!("service_install", "failed", { "tenant" => "fleet", "change_request" => rebuild.id })
    expect(ServiceMarketplace.new(fleet).retry_install?).to be(true)
    vm_access!
    post install_services_instance_path(fleet)
    expect(Run.where(job_type: "service_install").order(:id).last.parameters).to eq("tenant" => "fleet", "change_request" => rebuild.id)
    rebuild.update_columns(services_plan_hash: nil) # nothing to install again
    expect(ServiceMarketplace.new(fleet).request_change).to be_nil
  end

  # SERVICES-CHECK-APPROVE: a first install refused because main changed after the request's approval, then Check and
  # approve: the existing check, shown on the change's page, approved with a second factor, then applied from main.
  it "checks and approves main's services for a refused first install, a failed check-and-approve, or drift, and says when it can't" do
    totp_secret = enrol_second_factor(operator).first
    record("fleet", "docker" => {})
    request = request!({ "docker" => {} })
    install = run!("service_install", "failed", { "tenant" => "fleet", "change_request" => request.id },
                   lines: [ "Failed: fleet's services file or Ansible roles on main aren't the ones its request approved" ])
    install.update!(failure_reason: "needs_approval")
    get instance_path(fleet, tab: "services")
    dump("services-check-approve")
    expect(card("Docker")).to eq([ "Docker", "Install failed", "Nothing was installed: main's services file or Ansible roles changed after its request was approved. " \
                                                               "Check and approve checks main as it is now and applies it once you approve." ])
    expect(page.at_css("#service_docker form button").text).to eq("Check and approve")
    expect(page.css("#services_check form").map { _1.at_css("button").text }).to eq([ "Check now" ]) # offered once, on the card

    post check_approve_services_instance_path(fleet)
    expect(flash[:alert]).to eq("Nothing was opened. Set up Instance access in Settings, Integrations first.")
    expect(ChangeRequest.where(kind: "services")).to be_empty
    vm_access!
    expect { post check_approve_services_instance_path(fleet) }.to change(ChangeRequest, :count).by(1)
    change = ChangeRequest.last
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to eq("Checking fleet's services. It needs your approval once it is ready.")
    expect(change).to have_attributes(kind: "services", state: "proposing", checks_main?: true, pr_number: nil, title: "Check and approve fleet's services in fleet")
    expect(Run.last).to have_attributes(job_type: "service_propose", parameters: { "tenant" => "fleet", "change_request" => change.id })
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).last).to have_attributes(actor_label: operator.email, target_label: change.audit_label)

    # While it is open: the card links to it, and another is refused.
    get instance_path(fleet, tab: "services")
    expect(card("Docker").last).to end_with("Change ##{change.id} checks main as it is now and is being opened.")
    expect(page.at_css("#service_docker .act a")["href"]).to eq(change_request_path(change))
    expect { post check_approve_services_instance_path(fleet) }.not_to change(ChangeRequest, :count) # not offered while it is open
    expect(flash[:alert]).to eq("Nothing was opened. Check and approve is for a failed install Retry can't run, or an instance whose services drifted: fleet needs neither now.")
    follow_redirect!

    # The check waits on the change's page; approval needs a second factor and the check shown.
    check = run!("service_propose", "succeeded", { "tenant" => "fleet", "change_request" => change.id }, summary: "Ansible's check: 1 task would change.")
    change.waiting_on!(plan_run: check, plan: Runs::ServicesPlan.for("services", "a" * 40, check.summary), head_sha: "a" * 40, base_sha: nil)
    get change_request_path(change)
    dump("services-check-approve-change")
    text = page.text.squish
    expect(text).to include("Ansible's check: 1 task would change.", "Bring fleet's services up to date", "Ansible's check, which changes nothing.", "aaaaaaa on main",
                            "#{Generated::ServicesFile.path_for('fleet', 'fleet')} not written")
    expect(page.at_css("#no_files").text).to eq("None: main's own file is checked. There's nothing to merge.")
    expect(page.text).not_to include("on GitHub")
    post approve_change_request_path(change), params: { plan_hash: change.plan_hash }
    expect(change.reload.state).to eq("waiting_for_approval")
    post approve_change_request_path(change), params: { second_factor_code: totp_code(totp_secret), plan_hash: change.plan_hash }
    expect(flash[:notice]).to eq("Approved. The worker applies main with Ansible.")
    expect(change.reload).to have_attributes(state: "applying", approved_plan_hash: change.plan_hash, approved_head_sha: "a" * 40)
    expect(Run.last).to have_attributes(job_type: "service_apply", parameters: { "tenant" => "fleet", "change_request" => change.id })
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_APPROVED).last.changeset).to include("plan_hash" => change.plan_hash, "commit" => "a" * 40, "pull_request" => nil)

    # Its apply failed: it can't be planned again, so the card offers Check and approve again; its page says so too.
    change.update!(state: "failed", failure: "Ansible didn't finish on fleet (1 unreachable, 0 failed)")
    run!("service_apply", "failed", { "tenant" => "fleet", "change_request" => change.id }, summary: "Ansible didn't finish",
         lines: [ "TASK [docker : Install Docker] ***", "fatal: [fleet-vm.example.net]: FAILED! => {}" ])
    get instance_path(fleet, tab: "services")
    expect(card("Docker").last).to eq("Ansible stopped at \"Install Docker\": Ansible didn't finish. Check and approve checks main as it is now and applies it once you approve.")
    expect(page.at_css("#service_docker form")["action"]).to eq(check_approve_services_instance_path(fleet))
    get change_request_path(change)
    expect(page.text.squish).to include("Approved by #{operator.email},", "Needs attention", "Ansible didn't finish on fleet (1 unreachable, 0 failed)", "fleet's Services tab")

    # Applied, and a later check found drift: offered beside Check now, as nothing failed.
    change.update!(state: "applied")
    Run.where(job_type: "service_apply").update_all(state: "succeeded", failure_reason: nil)
    ServiceCheck.create!(tenant: "fleet", name: "fleet", run: run!("service_check", "succeeded", { "tenant" => "fleet", "instance" => "fleet" }), state: "drifted",
                         changed_tasks: 2, checked_at: Time.current)
    get instance_path(fleet, tab: "services")
    dump("services-check-approve-drift")
    expect(card("Docker")[1]).to eq("Installed")
    expect(page.css("#services_check form").map { _1.at_css("button").text }).to eq([ "Check now", "Check and approve" ])
    # In sync: nothing to offer.
    ServiceCheck.update_all(state: "in_sync", changed_tasks: 0)
    get instance_path(fleet, tab: "services")
    expect(page.css("#services_check form").map { _1.at_css("button").text }).to eq([ "Check now" ])
    expect(ServiceMarketplace.new(sandbox).check_and_approve?).to be(false) # no services on main
    expect { post check_approve_services_instance_path(fleet) }.not_to change(ChangeRequest, :count) # not offered: refused
    expect(flash[:alert]).to start_with("Nothing was opened. Check and approve is for a failed install Retry can't run")
  end

  # MOVE-RESTARTS-SERVICES: the services_restart run, started from the Docker tab (SERVICE-TABS-DOCKER), not from here; a
  # failed one offers Retry on its page.
  it "restarts containers only with docker, once, and offers Retry on a failed run's page" do
    record("fleet", "docker" => {}, "postgres" => postgres)
    record("sandbox", "postgres" => postgres)
    get instance_path(fleet, tab: "services")
    expect(page.at_css("#restart_services")).to be_nil

    vm_access!
    infrastructure_app!("hostilecity/op-works", actor: operator)
    post restart_services_instance_path(fleet)
    expect(flash[:alert]).to eq("Set up the ESXi host in Settings, Integrations first.")
    Integration.transaction { Integration.for("vsphere").change!(settings: { server: "esxi.lan", user: "svc-console" }, secret: "p" * 20, actor: operator) }
    post restart_services_instance_path(sandbox)
    expect(flash[:alert]).to eq("sandbox has no Docker on main.")
    expect(Run.where(job_type: "services_restart")).to be_empty

    expect { post restart_services_instance_path(fleet) }.to change(Run, :count).by(1)
    restart = Run.last
    expect(restart).to have_attributes(job_type: "services_restart", root: "fleet", parameters: { "tenant" => "fleet", "instance" => "fleet" },
                                       started_by_type: "operator", started_by_id: operator.id)
    expect(response).to redirect_to(instance_path(fleet, tab: "docker"))
    expect { post restart_services_instance_path(fleet) }.not_to change(Run, :count)
    expect(flash[:notice]).to eq("A restart on fleet is already on its way.")

    get run_path(restart)
    expect(page.at_css("#retry_services_restart")).to be_nil
    restart.update!(state: "failed", failure_reason: "check_failed", finished_at: Time.current,
                    summary: "Docker on fleet restarted, but web-web-1a2b: its upstream resolvers are loopback (127.0.0.1, ::1), which answer nothing. Try again.")
    get run_path(restart)
    dump("services-restart-failed")
    retry_button = page.at_css("#retry_services_restart")
    expect(retry_button.text).to eq("Try again")
    expect(retry_button.ancestors("form").first["action"]).to eq(restart_services_instance_path(fleet))
    expect(retry_button.ancestors("form").first["data-turbo-confirm"]).to start_with("Restart Docker and the long-lived containers on fleet?")
    expect(page.text.squish).to include("Restarts them again. A move it followed stays done.")
    expect { post restart_services_instance_path(fleet) }.to change(Run, :count).by(1)
    expect(response).to redirect_to(instance_path(fleet, tab: "docker"))

    # Not offered for a run of another type, or once the instance has no docker.
    get run_path(run!("service_check", "failed", { "tenant" => "fleet", "instance" => "fleet" }))
    expect(page.at_css("#retry_services_restart")).to be_nil
    # The console's own instance: its Docker runs the worker, so it's restarted by hand.
    allow(MoveRequest).to receive(:console_vm?).and_return(true)
    expect { post restart_services_instance_path(fleet) }.not_to change(Run, :count)
    expect(flash[:alert]).to eq("fleet runs this console: a restart would stop it.")
    get run_path(restart)
    expect(page.at_css("#retry_services_restart")).to be_nil
    allow(MoveRequest).to receive(:console_vm?).and_call_original

    InstanceService.where(name: "fleet").update_all(services: { "postgres" => postgres })
    get run_path(restart)
    expect(page.at_css("#retry_services_restart")).to be_nil
  end

  # FLEET-AGENT-SERVICE: the fleet agent is a card like the others, installed by Ansible, with no tab; its card says
  # whether fleet-cmdb has the host online and links there, Remove is on the card and really uninstalls it, after the
  # VM's name, and it isn't offered on a family no agent release supports.
  describe "the fleet agent (FLEET-AGENT-SERVICE)" do
    before { fleet_cmdb_dashboard! }

    def fleet_cmdb! = Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan", dashboard_url: "https://fleet.example.com" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }

    def agent_card = rows.find { _1.at_css("strong").text == "Fleet agent" }

    it "installs from its card, saying what the tenant must allow out, once fleet-cmdb is set up" do
      record("fleet", "docker" => {})
      get instance_path(fleet, tab: "services", install: "fleet_agent")
      dialog = page.at_css("dialog#service_dialog")
      expect(dialog.at_css("h2").text).to eq("Install Fleet agent on fleet")
      expect(dialog.text.squish).to include("Adds the fleet agent to fleet. The worker gets a one-time token from fleet-cmdb when it applies. fleet-cmdb's rollouts upgrade and roll it back after that.",
                                            "fleet's tenant needs outbound to raw.githubusercontent.com and fleet-cmdb's agent API in a protected or private posture. " \
                                            "Add them on the tenant's Access tab first, or the install fails.")
      expect(dialog.at_css(".svc-callout").text).to eq("The fleet agent needs fleet-cmdb set up in Settings, Integrations.") # said before anything is typed
      expect(dialog.at_css("button[type=submit]")["disabled"]).to be_present
      expect(dialog.at_css("select#services_request_inputs_fleet_agent_version")["disabled"]).to be_present
      expect(dialog.at_css("#services_request_inputs_fleet_agent_version_hint").text).to eq("No release to choose: fleet-cmdb isn't set up in Settings, Integrations.")
      post install_service_instance_path(fleet), params: { services_request: { service: "fleet_agent" } }
      expect(page.at_css("[role=alert]").text).to include("The fleet agent needs fleet-cmdb set up in Settings, Integrations")
      expect(ChangeRequest.count).to eq(0)
      expect(a_request(:get, %r{api.github.com/repos/hostilecity/fleet-security})).not_to have_been_made # nothing read until it is set up

      fleet_cmdb!
      stub_fleet_releases(tags: %w[0.1.1 0.2.0 0.3.0])
      post install_service_instance_path(fleet), params: { services_request: { service: "fleet_agent" } }
      change = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(title: "Install Fleet agent on fleet in fleet", uninstalls: [])
      expect(change.files.sole["services"]).to include("services" => { "docker" => {}, "fleet_agent" => { "version" => "0.3.0" } }) # the latest, by default
      expect(change.files.sole["services"]["content"]).to include("fleet_agent:\n  version: 0.3.0").and(satisfy { !_1.include?("token") })
    end

    # Owner, 2026-12-17: the release is chosen at install, the latest fleet-cmdb serves preselected; fleet-cmdb upgrades and
    # rolls back after that. The install is refused while its releases can't be read.
    it "offers fleet-cmdb's releases in the install dialog, the latest chosen, and installs the one picked" do
      fleet_cmdb!
      stub_fleet_releases(tags: %w[0.1.1 0.2.0 0.3.0 0.4.0], served: %w[0.1.1 0.2.0 0.3.0])
      record("fleet", "docker" => {})
      get instance_path(fleet, tab: "services", install: "fleet_agent")
      dump("fleet-agent-install")
      dialog = page.at_css("dialog#service_dialog")
      select = dialog.at_css("select#services_request_inputs_fleet_agent_version")
      expect(select["name"]).to eq("services_request[inputs][fleet_agent][version]")
      expect(select.css("option").map { [ _1.text, _1["value"] ] }).to eq([ [ "0.3.0 (latest)", "0.3.0" ], [ "0.2.0", "0.2.0" ], [ "0.1.1", "0.1.1" ] ]) # 0.4.0 isn't imported
      expect(select.at_css("option[selected]")["value"]).to eq("0.3.0")
      expect(dialog.at_css("label[for=services_request_inputs_fleet_agent_version]").text).to eq("Release")
      expect(dialog.at_css("#services_request_inputs_fleet_agent_version_hint").text).to start_with("The release to install, the latest by default.")
      expect(dialog.at_css("details")).to be_nil # shown, not folded away with optional settings
      expect(dialog.at_css(".svc-callout").text).not_to include("can't be read")
      expect(dialog.at_css("button[type=submit]")["disabled"]).to be_nil

      post install_service_instance_path(fleet), params: { services_request: { service: "fleet_agent", inputs: { fleet_agent: { version: "9.9.9" } } } }
      expect(page.at_css("[role=alert]").text).to include("Fleet agent 9.9.9 isn't a release fleet-cmdb offers for this instance: choose one of 0.3.0, 0.2.0, 0.1.1.")
      post install_service_instance_path(fleet), params: { services_request: { service: "fleet_agent", inputs: { fleet_agent: { version: "0.4.0" } } } }
      expect(page.at_css("[role=alert]").text).to include("Fleet agent 0.4.0 isn't a release fleet-cmdb offers")
      expect(ChangeRequest.count).to eq(0)
      post install_service_instance_path(fleet), params: { services_request: { service: "fleet_agent", inputs: { fleet_agent: { version: "0.2.0" } } } }
      expect(ChangeRequest.last.files.sole["services"]["services"]).to eq("docker" => {}, "fleet_agent" => { "version" => "0.2.0" })
    end

    it "refuses the install, saying why, while fleet-cmdb's releases can't be read" do
      fleet_cmdb!
      stub_request(:get, Integrations::FleetReleases::TAGS).to_return(status: 500, body: "{}")
      record("fleet", "docker" => {})
      get instance_path(fleet, tab: "services", install: "fleet_agent")
      dump("fleet-agent-install-unreadable")
      dialog = page.at_css("dialog#service_dialog")
      refusal = "fleet-cmdb's agent releases can't be read, so the release to install can't be chosen: GitHub answered HTTP 500 for hostilecity/fleet-security's release tags. Try again."
      expect(dialog.at_css(".svc-callout").text).to eq(refusal)
      expect(dialog.at_css("button[type=submit]")["disabled"]).to be_present
      expect(dialog.at_css("select#services_request_inputs_fleet_agent_version")).to have_attributes(children: be_empty)
      post install_service_instance_path(fleet), params: { services_request: { service: "fleet_agent", inputs: { fleet_agent: { version: "0.3.0" } } } }
      expect(page.at_css("[role=alert]").text).to include("Nothing was opened. #{refusal}")
      expect(ChangeRequest.count).to eq(0)
      stub_fleet_releases(url: "https://fleet.example.lan", tags: %w[0.1.1], served: [])
      post install_service_instance_path(fleet), params: { services_request: { service: "fleet_agent" } }
      expect(page.at_css("[role=alert]").text).to include("fleet-cmdb serves none of the newest agent releases (0.1.1): import one on its Agents page")
      expect(ChangeRequest.count).to eq(0)
    end

    it "shows it installed with where fleet-cmdb has the host, no tab, and Remove on the card, which uninstalls it after the VM's name" do
      fleet_cmdb!
      stub_fleet_releases
      record("fleet", "docker" => {}, "fleet_agent" => { "version" => "0.2.0" })
      fleet.update!(fleet_host_id: 245, fleet_liveness: "online", fleet_read_at: 10.minutes.ago)
      get instance_path(fleet, tab: "services")
      dump("fleet-agent-installed")
      expect(card("Fleet agent")).to eq([ "Fleet agent", "Installed", "Online in fleet-cmdb" ])
      expect(agent_card.at_css("a[target=_blank]")["href"]).to eq("https://fleet.example.com/?q=fleet")
      expect(agent_card.at_css("a#remove_fleet_agent")["href"]).to eq(instance_path(fleet, tab: "services", remove: "fleet_agent"))
      expect(tabs).to eq(%w[Overview Services Docker Disks Settings]) # the fleet agent has none
      expect(rows.map { _1.at_css("a.hit")&.[]("href") }.compact).to eq([ instance_path(fleet, tab: "docker") ]) # only a service with a tab opens one
      { "online" => %w[grn ok], "stale" => %w[amb warn], "offline" => %w[red bad] }.each do |liveness, (color, kind)|
        fleet.update!(fleet_liveness: liveness)
        get instance_path(fleet, tab: "services")
        expect([ agent_card.at_css(".ico.#{color}"), agent_card.at_css(".stt.#{kind}") ]).to all(be_present)
      end
      expect(card("Fleet agent")).to eq([ "Fleet agent", "Offline", "In fleet-cmdb" ])
      fleet.update!(fleet_liveness: nil, fleet_read_at: nil)
      get instance_path(fleet, tab: "services")
      expect(card("Fleet agent").last).to eq("Not read from fleet-cmdb yet")
      fleet.update!(fleet_host_id: nil)
      get instance_path(fleet, tab: "services")
      expect(card("Fleet agent").last).to eq("Not pre-registered by the console")

      # No settings to change once installed: fleet-cmdb upgrades and rolls it back (owner, 2026-12-17).
      post edit_service_instance_path(fleet), params: { services_request: { service: "fleet_agent", inputs: { fleet_agent: { version: "0.3.0" } } } }
      expect(page.at_css("[role=alert]").text).to include("Fleet agent has no settings to change: its release is chosen at install, and fleet-cmdb upgrades and rolls it back.")
      expect(ChangeRequest.count).to eq(0)

      get instance_path(fleet, tab: "services", remove: "fleet_agent")
      dump("fleet-agent-remove")
      dialog = page.at_css("dialog#service_dialog")
      expect(dialog.at_css("h2").text).to eq("Remove Fleet agent from fleet?")
      expect(dialog.text.squish).to include("This uninstalls the agent and retires fleet's host in fleet-cmdb.", "Ansible stops and uninstalls the agent, then the worker retires the host",
                                            "For an older one, the run says so and you retire it in fleet-cmdb by hand.", "Type fleet to confirm")
      expect(dialog.at_css("button[type=submit]").text).to eq("Uninstall and retire")
      expect(dialog.at_css("a.x")["href"]).to eq(instance_path(fleet, tab: "services"))
      post remove_service_instance_path(fleet), params: { services_request: { service: "fleet_agent" }, confirm_name: "flee" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("dialog#service_dialog").text).to include("type fleet exactly to confirm")
      expect(ChangeRequest.count).to eq(0)
      post remove_service_instance_path(fleet), params: { services_request: { service: "fleet_agent" }, confirm_name: "fleet" }
      change = ChangeRequest.last
      expect(change).to have_attributes(title: "Remove Fleet agent from fleet in fleet", uninstalls: [ "fleet_agent" ], removes_agent?: true)
      expect(change.files.sole["services"]["services"]).to eq("docker" => {})

      # Once applied, its host must be retired before the agent can be installed again.
      InstanceService.where(name: "fleet").update_all(services: { "docker" => {} })
      [ [ "applied", "retire_failed" ], [ "applied", nil ], [ "failed", "retiring" ] ].each do |state, fleet_state|
        change.update_columns(state:, fleet_state:)
        post install_service_instance_path(fleet), params: { services_request: { service: "fleet_agent" } }
        expect(page.at_css("[role=alert]").text).to include("Change ##{change.id} removed the fleet agent and hasn't retired its host in fleet-cmdb"), [ state, fleet_state ].inspect
      end
      change.update_columns(state: "failed", fleet_state: nil) # failed before the uninstall: nothing to wait for
      post install_service_instance_path(fleet), params: { services_request: { service: "fleet_agent" } }
      expect(ChangeRequest.last.title).to eq("Install Fleet agent on fleet in fleet")
      ChangeRequest.last.update_columns(state: "rejected")
      change.update_columns(state: "applied")
      change.update_columns(fleet_state: "retired")
      post install_service_instance_path(fleet), params: { services_request: { service: "fleet_agent" } }
      expect(ChangeRequest.last.title).to eq("Install Fleet agent on fleet in fleet")
    end

    it "keeps Remove on a failed install's card, and isn't offered where no release supports the family" do
      record("fleet", "docker" => {}, "fleet_agent" => {})
      change = ChangeRequest.create!(root: "fleet", title: "Install Fleet agent", kind: "services", state: "failed", merge_sha: "d" * 40, merged_at: 1.hour.ago,
                                     files: [ { "services" => { "name" => "fleet", "services" => { "docker" => {}, "fleet_agent" => {} } } } ], **ChangeRequest.requested_by(operator))
      run!("service_apply", "failed", { "tenant" => "fleet", "change_request" => change.id },
           lines: [ "TASK [fleet_agent : Install and enroll the agent] ****", "fatal: [fleet-vm.hostilecity.net]: FAILED! => {\"censored\": \"hidden\"}" ])
      get instance_path(fleet, tab: "services")
      expect(card("Fleet agent")[1]).to eq("Install failed")
      expect(agent_card.at_css("a#remove_fleet_agent")).to be_present

      sandbox.update!(family: "ubuntu2604")
      get instance_path(sandbox, tab: "services")
      expect(card("Fleet agent")[1]).not_to eq("Not offered") # since 0.2.0
      allow(ImageFamilies).to receive(:[]).and_call_original
      allow(ImageFamilies).to receive(:[]).with("ubuntu2604").and_return(ImageFamilies["ubuntu2604"].with(fleet_agent_since: nil))
      get instance_path(sandbox, tab: "services")
      dump("fleet-agent-not-offered")
      expect(card("Fleet agent")).to eq([ "Fleet agent", "Not offered", "No agent release supports Ubuntu 26.04 LTS yet" ])
      expect(agent_card.at_css("a")).to be_nil
      post install_service_instance_path(sandbox), params: { services_request: { service: "fleet_agent" } }
      expect(page.at_css("[role=alert]").text).to include("No agent release supports Ubuntu 26.04 LTS yet.")
    end
  end
end
