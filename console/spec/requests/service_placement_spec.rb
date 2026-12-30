require "rails_helper"

# Placeable paths (VOLUME-ROLES, FR-7.3, ADR 0017's amendment; mockup services-v3-install-volumes.html): a service's
# data paths go on one of the instance's volumes, each in its own folder, or stay on the system disk; set at install only,
# shown read-only after; and what each disk holds in the Disks screen's Service data column.
RSpec.describe "Service placement on volumes", :signed_in, type: :request do
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let!(:tenant) { new_tenant!("orchard", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true) }
  let!(:db) { Instance.create!(tenant: "orchard", name: "db-1", address: "module.db-1", in_git: true, in_state: true, power_state: "on", family: "debian13", disk_gb: 40) }
  let!(:bare) { Instance.create!(tenant: "orchard", name: "db-2", address: "module.db-2", in_git: true, in_state: true, power_state: "on", family: "debian13", disk_gb: 40) }
  let(:postgres) { { "app_user" => "web_app", "app_databases" => %w[web_app_production], "app_password" => { "secret" => "WEB_APP_DB" } } }
  let(:typed) { { app_user: "web_app", app_databases: "web_app_production", app_password: "WEB_APP_DB" } }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
    ServiceSecret.put!(name: "WEB_APP_DB", value: "the database password", actor: operator)
    %w[data logs].each_with_index do |name, i|
      Volume.create!(tenant: "orchard", address: "vsphere_virtual_disk.db-1_#{name}", path: "volumes/db-1/#{name}.vmdk", name:, instance_name: "db-1", attached_to: "db-1",
                     observed_at: Time.current, declared_gb: 100, recorded_gb: 100, real_gb: 100, unit_number: i + 1)
    end
  end

  def page = Nokogiri::HTML(response.body)

  def dialog = page.at_css("dialog#service_dialog")

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def record(name, services) = InstanceService.create!(tenant: "orchard", name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)

  def install(instance, postgres_inputs, docker_inputs = {})
    post install_service_instance_path(instance), params: { services_request: { service: "postgres", inputs: { postgres: postgres_inputs, docker: docker_inputs }, backups: { method: "none" } } }
  end

  it "places each path the install adds on a volume or the system disk, in its own folder, and keeps a service's off another instance's volumes" do
    record("db-1", {})
    get instance_path(db, tab: "services", install: "postgres")
    dump("placement-install")
    storage = dialog.css("[data-controller=placement]")
    expect(storage.map { _1.at_css("label").text }).to eq([ "Docker data root", "PostgreSQL data directory" ])
    expect(storage.first.css("option").map(&:text)).to eq([ "System disk", "data", "logs" ])
    expect(storage.map { _1.at_css("[data-placement-target=path]").text }).to eq(%w[/var/lib/docker /opt/postgres/data])
    expect(JSON.parse(storage.last["data-placement-paths-value"])).to eq("" => "/opt/postgres/data", "data" => "/srv/data/postgresql/17", "logs" => "/srv/logs/postgresql/17")
    expect(dialog.css("h3").map(&:text)).to eq([ "Settings", "Storage", "Backups", "What orchard can't reach yet" ])

    install(db, typed.merge(data_volume: "other"))
    expect(page.at_css("dialog#service_dialog [role=alert]").text).to include("PostgreSQL data directory can't go on other: it isn't one of db-1's volumes.")
    install(db, typed.except(:app_user).merge(data_volume: "data"), { data_root_volume: "" })
    expect(dialog.at_css("#services_request_inputs_postgres_data_volume option[selected]").text).to eq("data") # as chosen
    expect(dialog.at_css("#services_request_inputs_postgres_data_volume_path").text).to eq("/srv/data/postgresql/17")
    expect(ChangeRequest.count).to eq(0)
  end

  it "writes the placement to the services file by volume name, and the path a role gets from the catalog" do
    record("db-1", {})
    install(db, typed.merge(data_volume: "data"), { data_root_volume: "data" })
    change = ChangeRequest.last
    expect(response).to redirect_to(change_request_path(change))
    expect(change.files.sole.dig("services", "services")).to eq("docker" => { "data_root_volume" => "data" }, "postgres" => postgres.merge("data_volume" => "data"))
    entry = catalog.fetch("postgres")
    expect([ entry.placed_path("data_volume", "data"), entry.placed_path("data_volume", nil) ]).to eq(%w[/srv/data/postgresql/17 /opt/postgres/data])
  end

  it "shows the placement read-only once installed, refuses a change of it, and shows no Storage on an instance without volumes" do
    record("db-1", "docker" => { "data_root_volume" => "data" }, "postgres" => postgres.merge("data_volume" => "data"))
    get instance_path(db, tab: "postgres", edit: "postgres")
    dump("placement-edit")
    placed = dialog.at_css("#services_request_inputs_postgres_data_volume_placed")
    expect(placed.text.squish).to eq("Data directory data · /srv/data/postgresql/17 Set at install")
    expect(dialog.css("select[name*=data_volume]")).to be_empty
    post edit_service_instance_path(db), params: { services_request: { service: "postgres", inputs: { postgres: typed.merge(data_volume: "logs") } } }
    expect(page.at_css("dialog#service_dialog [role=alert]").text).to include("PostgreSQL data directory is set at install: it stays where it is. Nothing ever moves.")
    # A whole file written otherwise is refused too: nothing ever moves.
    request = ServicesRequest.new(instance: db, services: { "docker" => {}, "postgres" => postgres.merge("data_volume" => "data") })
    expect(request).not_to be_valid
    expect(request.errors[:base]).to include("Docker data root is set at install: it stays on data. Nothing ever moves.")
    # The About card says where its data is. Docker's tab leaves that to Disks (SERVICE-TABS-DOCKER), and has nothing to edit.
    get instance_path(db, tab: "postgres")
    expect(page.at_css("section[aria-labelledby=about_heading]").text).to include("Data directorydata/srv/data/postgresql/17")
    get instance_path(db, tab: "docker")
    expect(page.at_css("#edit_docker")).to be_nil

    record("db-2", {})
    get instance_path(bare, tab: "services", install: "postgres")
    dump("placement-no-volumes")
    expect(dialog.css("h3").map(&:text)).to eq([ "Settings", "Backups", "What orchard can't reach yet" ])
    expect(dialog.css("[data-controller=placement]")).to be_empty
  end

  # Review of #354: a removed service's placement would be forgotten, so the volume's Delete would pass and an install
  # again could start empty elsewhere. A placed service stays; one on the system disk is removed, and the role refuses an
  # install again on a volume while its data is on the system disk (ansible/tests/test_volume_roles.py).
  it "refuses removing a service whose data is on a volume, and removes one whose data is on the system disk" do
    record("db-1", "docker" => { "data_root_volume" => "data" }, "postgres" => postgres.merge("data_volume" => "logs"))
    post remove_service_instance_path(db), params: { services_request: { service: "postgres" }, confirm_name: "db-1" }
    expect(page.at_css("main dialog [role=alert]").text).to include("PostgreSQL can't be removed: its data directory is on logs, and nothing ever moves.")
    request = ServicesRequest.new(instance: db, services: {})
    expect(request).not_to be_valid
    expect(request.errors[:base]).to include("Docker can't be removed: its data root is on data, and nothing ever moves.",
                                             "PostgreSQL can't be removed: its data directory is on logs, and nothing ever moves.")
    expect(ChangeRequest.count).to eq(0)
    InstanceService.where(name: "db-1").delete_all
    record("db-1", "docker" => {}, "postgres" => postgres)
    post remove_service_instance_path(db), params: { services_request: { service: "postgres" }, confirm_name: "db-1" }
    expect(ChangeRequest.last.files.sole.dig("services", "services")).to eq("docker" => {})
    ChangeRequest.last.update_columns(state: "rejected")
    InstanceService.where(name: "db-1").delete_all
    record("db-1", "docker" => {})
    install(db, typed.merge(data_volume: "data")) # the console takes it; the role refuses it while /opt/postgres/data holds a cluster
    expect(ChangeRequest.last.files.sole.dig("services", "services", "postgres", "data_volume")).to eq("data")
  end

  it "shows each disk's service data on Disks, and what uses each volume" do
    record("db-1", "docker" => {}, "postgres" => postgres.merge("data_volume" => "data"))
    get disks_path
    dump("placement-disks")
    system = page.css(".tl .tn").find { _1.at_css(".c-inst a")&.text == "db-1" && _1.text.include?("System disk") }
    expect(system.at_css(".c-data").text.squish).to eq("Docker")
    data = page.at_css("#volume_#{Volume.find_by!(name: 'data').id}")
    expect(data.at_css(".c-data").text.squish).to eq("PostgreSQL")
    expect(page.at_css("#volume_#{Volume.find_by!(name: 'logs').id} .c-data").text.squish).to eq("—")
    users = VolumeChangeRequest.new(action: "delete", volume_id: Volume.find_by!(name: "data").id).users
    expect(Volume.users_sentence(users, "/srv/data")).to eq("PostgreSQL data directory is on /srv/data")
    # A file from before placement, a path typed under the mount: still counted, by its input's name.
    expect(Volume.users({ "postgres" => { "app_user" => "/srv/logs/x" } }, "/srv/logs")).to eq([ %w[postgres app_user] ])
    expect(Volume.users_sentence([ %w[postgres app_user] ], "/srv/logs")).to eq("postgres's app_user is on /srv/logs")
    # Before a plan has recorded a catalog that checks, only those count, and Disks shows no placement.
    allow(StoredCatalog).to receive(:catalog).and_raise(ServiceCatalog::Invalid, "bad")
    expect(Volume.recorded_catalog).to be_nil
  end

  # PLAUSIBLE-SERVICE: a service with a hostname input, drawn and installed from its catalog entry alone.
  it "installs Plausible with its hostname and its data on a volume, and says when the hostname isn't one" do
    record("db-1", {})
    get instance_path(db, tab: "services", install: "plausible")
    dump("plausible-install")
    expect(dialog.at_css("label[for=services_request_inputs_plausible_hostname]").text).to eq("Public hostname")
    expect(dialog.text.squish).to include("Empty means it's opened at this instance's own address", "The first person to open it makes the first account")

    install_plausible = ->(hostname) { post install_service_instance_path(db), params: { services_request: { service: "plausible", inputs: { plausible: { hostname:, data_volume: "data" } } } } }
    install_plausible.("https://stats.example.com")
    expect(page.at_css("dialog#service_dialog [role=alert]").text).to include("hostname isn't a valid hostname")
    expect { install_plausible.("") }.to change(ChangeRequest, :count).by(1) # opened at the instance's own address
    expect(ChangeRequest.last.files.last.dig("services", "services", "plausible")).to eq("data_volume" => "data")
  end
end
