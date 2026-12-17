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
  let(:runner) { { "repository" => "hostilecity/op-works", "labels" => %w[op-works-deploy] } }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
    ServiceSecret.put!(name: "CMDB_DB", value: "the database password", actor: operator)
  end

  def page = Nokogiri::HTML(response.body)

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def record(name, services) = InstanceService.create!(tenant: "fleet", name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)

  def cards = page.css("article.svc-card").map { [ _1.at_css("b").text, _1.at_css(".svc-pill").text, _1.at_css(".note")&.text.to_s ] }

  def card(title) = cards.find { _1.first == title }

  def tabs = page.css("nav[aria-label] a.tab-link").map { _1.text.squish }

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
    expect(cards).to eq([ [ "Docker", "Installed", "In step" ], [ "PostgreSQL", "Installed", "In step" ], [ "GitHub Actions runner", "Available", "" ],
                          [ "Fleet agent", "Not offered", "Installed at first boot, only on a VM requested with it" ] ])
    expect(page.css("#services_installed, #services_available").map(&:text)).to eq(%w[Installed Available])
    expect(page.css(".mk-seg a").map(&:text)).to eq([ "All 4", "Installed 2", "Available 2" ])
    expect(page.css(".mk-cat").map { _1.text.squish }).to eq([ "All 4", "Runtime 1", "Databases 1", "CI/CD 1", "Agents 1" ])
    expect(page.css("article.svc-card")[1].at_css(".svc-meta").text).to eq("Needs Docker")
    expect(page.css("article.svc-card")[0].at_css("a")["href"]).to eq(instance_path(fleet, tab: "docker"))
    expect(page.css("article.svc-card")[2].at_css("a")["href"]).to eq(instance_path(fleet, tab: "services", install: "github_runner"))
    # A tab per service on main and applied, after Services, in the marketplace's order.
    expect(tabs).to eq(%w[Overview Services Docker PostgreSQL Access Settings])

    get instance_path(fleet, tab: "services", q: "Post")
    expect(page.at_css("#services_found").text).to eq('Searching "Post"')
    expect(cards.map(&:first)).to eq(%w[PostgreSQL])
    get instance_path(fleet, tab: "services", show: "available", category: "ci")
    expect(cards.map(&:first)).to eq([ "GitHub Actions runner" ])
    expect(page.css(".mk-seg a[aria-current]").map(&:text)).to eq([ "Available 1" ])
    expect(page.css(".mk-cat[aria-current]").map { _1.text.squish }).to eq([ "CI/CD 1" ])
    get instance_path(fleet, tab: "services", show: "installed", category: "ci")
    expect(page.text).to include("No service here.")
    get instance_path(fleet, tab: "services", q: "kafka")
    expect(page.text).to include('No service matches "kafka".', "Services are Ansible roles added by a reviewed pull request")
  end

  it "installs PostgreSQL with Docker and weekly pg_dump backups in one change, and says why one isn't opened" do
    record("sandbox", {})
    get instance_path(sandbox, tab: "services")
    dump("services-empty")
    expect(tabs).to eq(%w[Overview Services Access Settings])
    expect(page.css("article.svc-card")[1].at_css(".svc-meta").text).to eq("Needs Docker: added with it")

    get instance_path(sandbox, tab: "services", install: "postgres")
    dump("services-install")
    dialog = page.at_css("dialog#service_dialog")
    expect(dialog.at_css("#service_dialog_title").text).to eq("Install PostgreSQL on sandbox")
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

    bucket!
    post install_service_instance_path(sandbox), params: { services_request: { service: "postgres", inputs: { postgres: typed } } }
    change = ChangeRequest.last
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to eq("Install PostgreSQL on sandbox in fleet. The worker is opening the pull request and checking it with Ansible.")
    expect(change).to have_attributes(kind: "services", title: "Install PostgreSQL on sandbox in fleet", target_path: "tf-config/tenants/fleet/instance_sandbox.services.yml")
    expect(change.files.sole.dig("services", "services")).to eq(
      "docker" => {}, "postgres" => postgres,
      "backup_agent" => { "method" => "pg_dump", "databases" => %w[cmdb_production], "at" => "03:00", "interval" => "weekly" }
    )

    get instance_path(sandbox, tab: "services")
    expect(cards.first(2)).to eq([ [ "Docker", "Installing", "Change ##{change.id} is being opened" ], [ "PostgreSQL", "Installing", "Change ##{change.id} is being opened" ] ])
    expect(page.css("article.svc-card")[0].at_css("a")["href"]).to eq(change_request_path(change))
    get instance_path(sandbox, tab: "services", install: "github_runner")
    expect(page.at_css("dialog#service_dialog .svc-callout").text).to include("Change ##{change.id} for sandbox's services is still open.")
    expect(page.at_css("dialog#service_dialog button[type=submit]")["disabled"]).to eq("disabled")
    expect(page.at_css("dialog#service_dialog").text).to include("Repository (required)")
  end

  it "installs a service without backups, and refuses one already there, one Ansible doesn't install, or one the catalog hasn't got" do
    record("fleet", "docker" => {})
    post install_service_instance_path(fleet), params: { services_request: { service: "github_runner", inputs: { github_runner: { repository: "hostilecity/op-works", labels: "op-works-deploy" } } } }
    expect(ChangeRequest.last.files.sole.dig("services", "services")).to eq("docker" => {}, "github_runner" => runner)
    ChangeRequest.last.update!(state: "rejected")

    post install_service_instance_path(fleet), params: { services_request: { service: "docker" } }
    expect(page.at_css("[role=alert]").text).to include("Docker is already on fleet.")
    post install_service_instance_path(fleet), params: { services_request: { service: "fleet_agent" } }
    expect(page.text).to include("fleet_agent isn't a service the console installs here.")
    post install_service_instance_path(fleet), params: { services_request: "x" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("dialog")).to be_nil # no dialog for no service
    get instance_path(fleet, tab: "services", install: "backup_agent")
    expect(page.at_css("dialog")).to be_nil # part of PostgreSQL: no card, no dialog
  end

  it "edits a service's settings from its tab, keeping the others" do
    record("fleet", "docker" => {}, "postgres" => postgres)
    get instance_path(fleet, tab: "docker")
    expect(page.at_css("#edit_docker")).to be_nil # no inputs, nothing to edit
    expect(page.at_css("#remove_docker")["href"]).to eq(instance_path(fleet, tab: "docker", remove: "docker"))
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
    expect(tabs).to include("PostgreSQL")
    expect(page.at_css("dialog#service_dialog [role=alert]").text).to include("Nothing was opened.")
    post edit_service_instance_path(fleet), params: { services_request: { service: "github_runner" } }
    expect(page.text).to include("GitHub Actions runner isn't on fleet.")
  end

  it "removes a service from its tab, refusing while another needs it, and asks for the VM's name for PostgreSQL" do
    record("fleet", "docker" => {}, "postgres" => postgres, "github_runner" => runner,
           "backup_agent" => { "method" => "pg_dump", "databases" => %w[cmdb_production], "interval" => "weekly", "at" => "03:00" })
    get instance_path(fleet, tab: "docker", remove: "docker")
    dump("services-remove-refused")
    expect(page.at_css("#service_dialog_title").text).to eq("Docker can't be removed: PostgreSQL and GitHub Actions runner need it")
    expect(page.at_css("dialog form")).to be_nil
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
    expect(page.at_css("dialog .svc-callout").text).to include("Change ##{change.id} for fleet's services is still open.")
    change.update!(state: "rejected")

    get instance_path(fleet, tab: "github_runner", remove: "github_runner")
    expect(page.at_css("dialog #confirm_remove")).to be_nil # nothing stops with it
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
    expect(page.css("article.svc-card")[0].at_css("a")["href"]).to eq(run_path(running))
    expect(tabs).to eq(%w[Overview Services Access Settings]) # no tab until it is applied

    running.update!(state: "failed", failure_reason: "error")
    run!("service_install", "failed", params, summary: "Ansible didn't finish installing fleet's services: 0 unreachable, 1 failed",
         lines: [ "TASK [docker : Install Docker] ***", "ok: [fleet-vm.example.net]", "TASK [github_runner : Register the runner] ***",
                  "fatal: [fleet-vm.example.net]: FAILED! => {\"msg\": \"token expired\"}" ])
    get instance_path(fleet, tab: "services")
    dump("services-failed")
    expect([ card("Docker"), card("GitHub Actions runner") ]).to eq([ [ "Docker", "Installed", "Not checked yet" ],
                                                                     [ "GitHub Actions runner", "Install failed", "Ansible stopped at \"Register the runner\": Ansible didn't finish installing fleet's services: " \
                                                                                                                   "0 unreachable, 1 failed. If a setting is wrong (an expired token, say), Edit settings opens a services change " \
                                                                                                                   "with new ones; otherwise Retry." ] ])
    runner_card = page.at_css("article[aria-labelledby=service_github_runner_title]")
    expect(runner_card.at_css("a")["href"]).to eq(instance_path(fleet, tab: "github_runner", edit: "github_runner"))
    expect(runner_card.at_css("form")["action"]).to eq(install_services_instance_path(fleet))
    # A failed service keeps its tab, with Edit settings and Remove.
    expect(tabs).to eq([ "Overview", "Services", "Docker", "GitHub Actions runner", "Access", "Settings" ])
    get instance_path(fleet, tab: "github_runner")
    expect(page.at_css("#edit_github_runner")).to be_present
    expect(page.at_css("#remove_github_runner")).to be_present

    post install_services_instance_path(fleet)
    expect(flash[:alert]).to eq("Set up VM access in Settings, Integrations first.")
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

    # Refused because main's file or roles changed since the approval: no Retry, a services change instead.
    Run.where(job_type: "service_install").where("parameters->>'change_request' = ?", request.id.to_s).delete_all
    run!("service_install", "failed", params, lines: [ "Failed: fleet's services file or Ansible roles on main aren't the ones its request approved" ]).update!(failure_reason: "needs_approval")
    get instance_path(fleet, tab: "services")
    expect(card("GitHub Actions runner").last).to end_with("Edit settings opens a services change that installs it again.")
    expect(card("Docker").last).to end_with("A services change installs it again.")
    expect(page.css("article.svc-card form")).to be_empty
    post install_services_instance_path(fleet)
    expect(flash[:alert]).to start_with("There is no failed first install of fleet's services to retry")

    # A services change whose apply stopped at a role's task: that service, with its change; another stop says so above.
    change = ChangeRequest.propose!(root: "fleet", title: "Services on fleet", kind: "services", actor: operator,
                                    files: [ { "services" => { "name" => "fleet", "services" => { "docker" => {}, "github_runner" => runner } } } ])
    change.update!(state: "failed")
    run!("service_apply", "failed", { "tenant" => "fleet", "change_request" => change.id }, summary: "Ansible didn't finish",
         lines: [ "TASK [github_runner : Register the runner] ***", "failed: [fleet-vm.example.net] (item=x)" ])
    get instance_path(fleet, tab: "services")
    expect(card("GitHub Actions runner")[1]).to eq("Install failed")
    expect(card("GitHub Actions runner").last).to end_with("Plan again on its change, or change its settings with Edit settings.")
    expect(page.css("article[aria-labelledby=service_github_runner_title] a").map { _1["href"] }).to eq([ instance_path(fleet, tab: "github_runner", edit: "github_runner"), change_request_path(change) ])
    run!("service_apply", "failed", { "tenant" => "fleet", "change_request" => change.id }, summary: "the change has no approval")
    get instance_path(fleet, tab: "services")
    expect(page.at_css("p.notice-alert").text).to include("The last apply of fleet's services didn't finish: the change has no approval.")
    expect([ card("Docker"), card("GitHub Actions runner") ].map { _1[1] }).to eq(%w[Installed Installed])
    # Once a services change has applied, the request's install is no longer retried.
    change.update!(state: "applied")
    Run.where(job_type: "service_apply").delete_all
    run!("service_install", "failed", params)
    expect(ServiceMarketplace.new(fleet).retry_install?).to be(false)
  end

  it "shows the fleet agent provisioned with the VM, linked to fleet-cmdb, and not offered where no release supports the family" do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:fleet_cmdb_dashboard_url).and_return("https://fleet.example.com")
    fleet.update!(fleet_agent: true)
    record("fleet", "docker" => {})
    get instance_path(fleet, tab: "services")
    agent = page.css("article.svc-card").find { _1.at_css("b").text == "Fleet agent" }
    expect(agent.at_css(".svc-pill").text).to eq("Installed")
    expect(agent.at_css(".note").text).to eq("Provisioned at first boot")
    expect(agent.at_css("a")["href"]).to eq("https://fleet.example.com/?q=fleet")
    expect(page.at_css("#services_installed + span, .mk-grp-h span").text).to eq("2") # not every installed service has a tab
    expect(tabs).to eq(%w[Overview Services Docker Access Settings]) # the fleet agent has none

    sandbox.update!(family: "ubuntu2604")
    get instance_path(sandbox, tab: "services")
    agent = page.css("article.svc-card").find { _1.at_css("b").text == "Fleet agent" }
    expect(agent.at_css(".note").text).to eq("No agent release supports Ubuntu 26.04 LTS yet")
  end
end
