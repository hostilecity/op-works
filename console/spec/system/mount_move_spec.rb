require "rails_helper"

# Moving PostgreSQL's data in the browser (MOUNT-MOVE; mockups mount-move*.html): the dialog by keyboard, its button naming
# the disk chosen, the same without JavaScript, how far the copy is without a reload, and nothing wider than a phone.
RSpec.describe "Moving PostgreSQL's data", type: :system do
  let(:volumes) { %w[orders media].each_with_index.map { |name, i| { "name" => name, "size_gb" => 100, "unit" => i + 1, "path" => "volumes/db-1/#{name}.vmdk" } } }
  let(:postgres) { { "app_user" => "shop", "app_databases" => %w[shop], "app_password" => { "secret" => "SHOP_DB_PASSWORD" } } }
  let(:operator) { Operator.first }
  let!(:instance) do
    values = { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian12_64Guest", "dns_zone" => "example.com", "disk_label" => "disk0", "network" => "public", "disk_uuid" => true, "volumes" => volumes }
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on", disk_count: 3, file_values: values, observed_at: Time.current)
  end

  before do
    volumes.each do |volume|
      Volume.create!(tenant: "legacy/fleet", address: "vsphere_virtual_disk.db-1_#{volume['name']}", path: volume["path"], name: volume["name"], instance_name: "db-1", attached_to: "db-1", observed_at: Time.current,
                     declared_gb: 100, recorded_gb: 100, real_gb: 100)
    end
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", services: { "docker" => {}, "postgres" => postgres }, commit_sha: "a" * 40, synced_at: Time.current)
    sign_in_in_browser
    ServiceSecret.put!(name: "SHOP_DB_PASSWORD", value: "a-password-for-the-shop", actor: operator)
  end

  def script_off! = page.driver.browser.page.command("Emulation.setScriptExecutionDisabled", value: true)

  def focused = page.evaluate_script("document.activeElement.id")

  def applying!
    move = { "service" => "postgres", "input" => "data_volume", "from" => nil, "to" => "orders", "backup" => nil, "found" => { "bytes" => 41.gigabytes } }
    change = ChangeRequest.create!(root: "legacy/fleet", title: "Move", kind: "services", state: "applying", files: [ { "services" => { "name" => "db-1", "services" => { "docker" => {}, "postgres" => { **postgres, "data_volume" => "orders" } }, "move" => move } } ],
                                   approved_plan_hash: "f" * 64, approved_head_sha: "d" * 40, **ChangeRequest.requested_by(operator))
    run = Run.create!(job_type: "service_apply", root: "legacy/fleet", state: "running", started_at: Time.current, parameters: { "tenant" => "legacy/fleet", "change_request" => change.id }, **Run.starter_columns(operator))
    change.update_columns(apply_run_id: run.id)
    Runs::StepRecorder.new(run).start(:copy_data)
    change
  end

  def says!(run, gigabytes)
    position = run.log_lines.maximum(:position).to_i + 1
    run.log_lines.create!(position:, stream: "out", text: %(    "msg": #{"OP_WORKS_POSTGRES_MOVING #{{ doing: 'copying', copied: gigabytes.gigabytes, of: 41.gigabytes }.to_json}".to_json}))
  end

  it "opens by keyboard, names the disk chosen, and closes to its button" do
    visit instance_path(instance, tab: "disks")
    find_by_id("move_postgres").send_keys(:enter)
    expect(page).to have_css("#disk_dialog h2", text: "Move PostgreSQL's data")
    choose "move_to_media"
    expect(page).to have_button("Move to media", exact: true)
    choose "move_to_orders"
    expect(page).to have_button("Move to orders", exact: true)
    page.send_keys(:escape)
    expect(page).to have_no_css("#disk_dialog")
    expect(focused).to eq("move_postgres")
    page.send_keys(:enter)
    choose "move_to_media"
    click_on "Move to media"
    expect(page).to have_css("h1", text: "Move PostgreSQL's data to media")
  end

  it "moves without JavaScript, and removes the old copy" do
    script_off!
    visit instance_path(instance, tab: "disks")
    find_by_id("move_postgres").click
    choose "move_to_media"
    find("#disk_dialog button.btn", exact_text: "Move").click
    expect(page).to have_css("h1", text: "Move PostgreSQL's data to media")
    change = ChangeRequest.last
    change.update_columns(state: "applied", merge_sha: "e" * 40)
    change.note_data_move!(moved: { at: Time.current.iso8601 }, kept: { path: "/opt/postgres/data.moved-1", bytes: 41.gigabytes })
    visit instance_path(instance, tab: "disks")
    find_by_id("remove_copy_#{change.id}").click
    find("#disk_dialog .btn-danger").click
    expect(page).to have_css("#old_copy_#{change.id}", text: "Removing")
  end

  it "says how far it is on open pages, without a reload" do
    change = applying!
    job = Runs::ServiceApplyJob.new
    job.instance_variable_set(:@run, change.apply_run)
    { change_request_path(change) => "#step_copy_data", instance_path(instance, tab: "disks") => "#postgres_data", instance_path(instance, tab: "postgres") => "#data_moving" }.each_with_index do |(path, css), i|
      visit path
      expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
      page.execute_script("window.stayed = true")
      says!(change.apply_run, 18 + i)
      perform_enqueued_jobs { job.send(:follow_move) }
      expect(page).to have_css(css, text: "#{18 + i} of 41 GB")
      expect(page.evaluate_script("window.stayed")).to be(true)
    end
  end

  it "fits a phone" do
    page.current_window.resize_to(390, 844)
    [ -> { instance_path(instance, tab: "disks") }, -> { instance_path(instance, tab: "disks", dialog: "move") }, -> { change_request_path(applying!) }, -> { instance_path(instance, tab: "disks") }, -> { instance_path(instance, tab: "postgres") } ].each do |path|
      visit path.call
      expect(page).to have_css("h1")
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 390
    end
  ensure
    page.current_window.resize_to(1400, 900)
  end
end
