require "rails_helper"

# The Settings tab's Image card and its Rebuild dialog (VOLUME-REBUILD, FR-7.2, ADR 0017; mockups settings-tab*.html;
# owner, 2026-12-21): the backup first when PostgreSQL's backup is on, skipped only with a second factor; data on
# the system disk said and confirmed by typing the name; and the card's states, each one line. The change page re-checks
# that confirmation at approval.
#
# REBUILD_DUMPS=<folder> saves each page as it renders, for the pull request's screenshots.
RSpec.describe "Rebuild", :signed_in, type: :request do
  let(:old_image) { "/rails/storage/images/debian13-2026-w47/debian13-2026-w47.ova" }
  let(:data) { { "name" => "data", "size_gb" => 10, "unit" => 1, "path" => "volumes/db-1/data.vmdk" } }
  let(:values) do
    { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
      "image_ovf" => old_image, "disk_uuid" => true, "volumes" => [ data ] }
  end
  let(:secret) { enrol_second_factor(operator).first }
  let!(:instance) do
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40,
                     guest_id: "debian11_64Guest", ovf_path: old_image, disk_count: 2, mac_address: "00:0c:29:aa:bb:cc")
  end

  def page = Nokogiri::HTML(response.body)

  def card = page.at_css("#rebuild")

  def text(css) = page.at_css(css)&.text&.squish

  def dialog = page.at_css("dialog#rebuild_dialog")

  def open_dialog(**params) = get(instance_path(instance, tab: "settings", dialog: "rebuild", **params))

  def kept = page.css("#rebuild_kept li").map { _1.text.squish }

  def dump(name)
    return unless ENV["REBUILD_DUMPS"]

    FileUtils.mkdir_p(ENV["REBUILD_DUMPS"])
    File.write(File.join(ENV["REBUILD_DUMPS"], "#{name}.html"), response.body)
  end

  # No card or dialog names a mechanism (screen principles; owner, 2026-12-21).
  after { expect([ card, dialog ].compact.map(&:text).join(" ")).not_to match(/pull request|\bplan\b|\bapply\b|\bADR\b|\.tf\b|worker/i) if response&.media_type == "text/html" && page.at_css("#rebuild") }

  def image!(version)
    run = Run.create!(job_type: "image_build", state: "succeeded", parameters: { "family" => "debian13" }, **Run.starter_columns(operator))
    Image.create!(family: "debian13", version:, state: "built", build_run: run, built_at: 1.week.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                  ova_path: "/rails/storage/images/#{version}/#{version}.ova", promoted_at: 1.day.ago)
  end

  def services!(services)
    InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)
  end

  def integrations!
    vm_access!(user: "opsuser")
    Integration.transaction { Integration.for("backup_bucket").change!(settings: { bucket: "backups-example" }, secret: BackupBundle.credential, actor: operator) }
  end

  def settings = get(instance_path(instance, tab: "settings"))

  def rebuild(**params) = post(rebuild_instance_path(instance), params:)

  before do
    ChangeRequest.create!(root: "legacy/fleet", title: "Request db-1", state: "applied", files: [ { "write" => values } ], merge_sha: "c" * 40, merged_at: 1.day.ago,
                          **ChangeRequest.requested_by(operator))
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    image!("debian13-2026-w47")
    image!("debian13-2026-w51")
    vm_access!
  end

  describe "with PostgreSQL's backup on" do
    before do
      services!({ "postgres" => { "data_volume" => "data" }, "backup_agent" => { "method" => "pg_dump", "databases" => [ "app" ], "interval" => "weekly", "at" => "03:00" } })
      integrations!
    end

    it "shows the image, that a newer one is promoted and what a rebuild keeps, on one line, with the rest in the dialog" do
      settings
      dump("card")
      expect(card.at_css("h3").text).to eq("Image")
      expect(text("#rebuild .setting-state")).to eq("debian13-2026-w47 Update available")
      expect(text("#rebuild_line")).to eq("Volumes and data are kept. Backed up first.")
      expect(dialog).to be_nil
      expect(card.at_css("#rebuild_open")["href"]).to eq(instance_path(instance, tab: "settings", dialog: "rebuild"))

      open_dialog
      dump("dialog-first-legacy")
      expect(dialog.at_css("h2").text).to eq("Rebuild db-1?")
      expect(dialog.text.squish).to include("Starts db-1 again from debian13-2026-w51.",
                                            "Its system disk is replaced: packages, system logs, home folders and SSH host keys. db-1 is offline while it rebuilds.")
      expect(kept).to eq([ "Volumes: data", "Name and DNS", "Services and their settings", "A backup is taken first; if it fails, the rebuild stops" ])
      expect(dialog.css("#rebuild_data_lost, #rebuild_skipped, input[name=confirm_name], input[name=second_factor_code], input[name=skip_backup]")).to be_empty # PostgreSQL is on its volume
      expect(dialog.at_css("form")["action"]).to eq(rebuild_instance_path(instance))
      expect(dialog.at_css("button[type=submit]").text).to eq("Rebuild")
      # Its MAC address is ESXi's: this one time, its address may change, and a legacy tenant's DHCP reservation, made by
      # hand, needs the new one (owner, 2026-12-21). Once its file sets a static one, every rebuild keeps it.
      expect(text("#rebuild_new_mac")).to eq("Its address may change, this one time. Then update any DHCP reservation to its new MAC address.")
      new_tenant!("shop", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true)
      api = Instance.create!(instance.attributes.except("id", "created_at", "updated_at").merge("tenant" => "shop", "name" => "api-1", "address" => "module.api-1", "disk_count" => 1))
      ChangeRequest.create!(root: "shop", title: "Request api-1", state: "applied", files: [ { "write" => values.except("volumes").merge("name" => "api-1", "network" => "tenant") } ],
                            merge_sha: "c" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator))
      get instance_path(api, tab: "settings", dialog: "rebuild")
      expect(text("#rebuild_new_mac")).to eq("Its address may change, this one time.")
      ChangeRequest.find_by!(title: "Request db-1").update_columns(files: [ { "write" => values.merge("mac_address" => "00:50:56:00:00:01") } ])
      open_dialog
      dump("dialog")
      expect(dialog.at_css("#rebuild_new_mac")).to be_nil
    end

    it "asks for a second factor in the dialog to skip the backup, by a link, so without script too" do
      secret
      open_dialog
      get dialog.at_css("#rebuild_skip")["href"]
      dump("dialog-skip")
      expect(kept).to eq([ "Volumes: data", "Name and DNS", "Services and their settings" ])
      expect(text("#rebuild_skipped")).to eq("No backup is taken first.")
      expect(dialog.at_css("input[name=skip_backup]")["value"]).to eq("1")
      expect(dialog.at_css("a.quiet-link")["href"]).to eq(instance_path(instance, tab: "settings", dialog: "rebuild"))
      expect_second_factor_form(dialog.at_css("form"), "rebuild db-1 without a backup")
      open_dialog
      expect(dialog.at_css("form")["data-second-factor"]).to be_nil # with the backup, none is needed
    end

    it "starts the backup, which holds the instance, and shows it backing up" do
      rebuild
      run = Run.find_by!(job_type: "backup_now")
      expect(run.parameters).to eq("tenant" => "legacy/fleet", "instance" => "db-1", "rebuild" => "rebuild")
      expect(response).to redirect_to(instance_path(instance, tab: "settings", anchor: "rebuild_heading"))
      expect(flash[:notice]).to eq("Rebuilding db-1: it is backed up first.")
      expect(ChangeRequest.where(kind: "rebuild")).to be_empty
      settings
      dump("backing-up")
      expect(text("#rebuild_state")).to eq("Rebuilding… backing up Details")
      expect(card.at_css("#rebuild_state a")["href"]).to eq(run_path(run))
      expect(card.css("#rebuild_open, #rebuild_image_state, #rebuild_line")).to be_empty
      expect(page.at_css("turbo-cable-stream-source[signed-stream-name='#{Turbo::StreamsChannel.signed_stream_name(:runs)}']")).to be_present # the line follows its runs
      open_dialog
      expect(dialog).to be_nil # none while one is under way
      expect(page.css("#resize_blocked, #move_blocked, #retire_blocked").map(&:text)).to eq([ "After the rebuild" ] * 3) # the other settings wait
      # Its failure is the card's, with the form again.
      run.update_columns(state: "failed", failure_reason: "exit_status")
      RunLog.new(run).console("Failed: A pg_dump of each database failed (op-works-backup.service: exit-code). A backup check was started.")
      settings
      dump("failed-before")
      expect(text("#rebuild_state")).to eq("The backup failed, so db-1 was not rebuilt. Details Retry")
      expect(card.at_css("#rebuild_state a")["href"]).to eq(run_path(run))
      expect(card.at_css("#rebuild_open")["href"]).to eq(instance_path(instance, tab: "settings", dialog: "rebuild")) # Retry asks again
      # The backup succeeded, and a refusal kept the rebuild from being opened.
      RunLog.new(run).console("Failed: #{RebuildRequest::NOT_OPENED}: db-1 is protected.")
      instance.update!(protected: true)
      settings
      expect(text("#rebuild_state")).to eq("db-1 was backed up, but not rebuilt. Details")
      expect(text("#rebuild_blocked")).to eq("Protected: can't be rebuilt")
    end

    it "says why nothing started when a backup runs already" do
      Runs.back_up_now!(tenant: "legacy/fleet", name: "db-1", actor: operator)
      rebuild
      expect(response).to have_http_status(:unprocessable_content)
      expect(dialog.at_css("[role=alert]").text).to include("A backup of db-1 is running already: rebuild once it ends.")
    end

    it "skips the backup only with a second factor, audited, opening the change at once" do
      rebuild(skip_backup: "1")
      expect(response).to have_http_status(:forbidden)
      expect(ChangeRequest.where(kind: "rebuild")).to be_empty
      rebuild(skip_backup: "1", second_factor_code: totp_code(secret))
      change = ChangeRequest.find_by!(kind: "rebuild")
      expect(response).to redirect_to(change_request_path(change))
      expect(Run.where(job_type: "backup_now")).to be_empty
      expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).last.changeset).to include("backup" => "skipped")
      change.update_columns(state: "waiting_for_approval", plan_hash: "p" * 64, head_sha: "b" * 40)
      get change_request_path(change)
      expect(page.at_css("#rebuild_backup").text.squish).to eq("Backup skipped")
    end

    it "shows the backup's time on the change it opened" do
      run = Run.create!(job_type: "backup_now", state: "succeeded", root: "legacy/fleet", finished_at: Time.utc(2026, 12, 21, 3, 4),
                        parameters: { "tenant" => "legacy/fleet", "instance" => "db-1", "rebuild" => "rebuild" }, **Run.starter_columns(operator))
      change = RebuildRequest.new(instance:, gate: run).submit!(actor: operator)
      change.update_columns(state: "waiting_for_approval", plan_hash: "p" * 64, head_sha: "b" * 40)
      get change_request_path(change)
      expect(page.at_css("#rebuild_backup").text.squish).to eq("Backed up 21 Dec 03:04 UTC · View log")
      expect(page.at_css("#rebuild_backup a")["href"]).to eq(run_path(run))
    end
  end

  describe "without a backup" do
    it "has no backup step or skip, opens the change at once, and shows it on one line until it is done" do
      settings
      expect(text("#rebuild_line")).to eq("Volumes and data are kept.")
      open_dialog(skip_backup: "1")
      expect(kept).to eq([ "Volumes: data", "Name and DNS" ]) # it has no services
      expect(dialog.css("#rebuild_skip, #rebuild_skipped, input[name=skip_backup]")).to be_empty
      rebuild
      change = ChangeRequest.find_by!(kind: "rebuild")
      expect(response).to redirect_to(change_request_path(change))
      expect(flash[:notice]).to eq("Rebuilding db-1. It needs your approval once it is ready.")
      settings
      expect(card.at_css("#rebuild_state").text.squish).to eq("Rebuilding… getting ready Details")
      change.update_columns(state: "waiting_for_approval")
      settings
      expect(card.at_css("#rebuild_state").text.squish).to eq("Rebuild is ready for your approval Review")
      expect(card.at_css("#rebuild_state a")["href"]).to eq(change_request_path(change))
      dump("approval")
      change.update_columns(state: "applying", approved_plan_hash: "f" * 64)
      settings
      expect(card.at_css("#rebuild_state").text.squish).to eq("Rebuilding… new system disk Details")
      dump("rebuilding")
      change.update_columns(state: "applied")
      run = Runs.mount_volumes!(tenant: "legacy/fleet", name: "db-1", actor: operator, change:)
      settings
      expect(text("#rebuild_state")).to eq("Rebuilding… starting Details")
      expect(card.at_css("#rebuild_state a")["href"]).to eq(run_path(run))
      run.update_columns(state: "failed", failure_reason: "exit_status")
      settings
      expect(text("#rebuild_state")).to start_with("db-1 was rebuilt, but its setup did not finish. Details")
      expect(card.at_css("#rebuild_state a")["href"]).to eq(run_path(run))
      expect(card.css("#rebuild_open, #rebuild_image_state")).to be_empty # Retry runs what is left
      # Retry carries the rebuild (review of #359): its volumes run again, which installs the services once it succeeds.
      expect(card.at_css("#rebuild_retry")).to be_present
      get run_path(run)
      retry_form = page.at_css("form:has(#retry_volumes)")
      expect(retry_form["action"]).to eq(rebuild_volumes_instance_path(instance))
      expect(retry_form.at_css("input[name=change_request]")["value"]).to eq(change.id.to_s)
      post rebuild_volumes_instance_path(instance), params: { change_request: change.id }
      again = Run.where(job_type: "volumes").order(:id).last
      expect(again).to have_attributes(id: be > run.id, parameters: { "tenant" => "legacy/fleet", "instance" => "db-1", "change_request" => change.id })
      expect(response).to redirect_to(run_path(again))
      post rebuild_volumes_instance_path(instance), params: { change_request: change.id }
      expect(flash[:alert]).to eq("There is no rebuild of db-1 whose volumes run is to be started again.") # one under way
      again.update_columns(state: "failed", failure_reason: "exit_status")
      allow(Runs).to receive(:mount_volumes!).and_return(nil)
      post rebuild_volumes_instance_path(instance), params: { change_request: change.id }
      expect(flash[:alert]).to eq("The volumes step on db-1 is already running.")
      grow = ChangeRequest.create!(root: "legacy/fleet", title: "Grow data", kind: "volume_grow", state: "waiting_for_approval", volume_path: data["path"],
                                   files: [ { "write" => values } ], **ChangeRequest.requested_by(operator))
      post rebuild_volumes_instance_path(instance), params: { change_request: change.id }
      expect(flash[:alert]).to eq("Change ##{grow.id} (Grow data) is open on db-1: run the volumes step once it is done.")
      grow.update_columns(state: "rejected")
      change.update_columns(state: "failed", failure: "the plan would update module.db-1")
      settings
      expect(text("#rebuild_state")).to eq("The rebuild failed. db-1 was not changed. Details Retry")
      expect(card.at_css("#rebuild_state a")["href"]).to eq(change_request_path(change))
    end

    it "says what state a rebuild that failed partway left the instance in, its change's page being where it goes on" do
      change = RebuildRequest.new(instance:).submit!(actor: operator)
      said = ->(**columns) do
        change.update_columns(state: "failed", merge_sha: "d" * 40, merged_at: Time.current, rebuild_identity: { "id" => "old" }, failure: "terraform exited with status 1",
                              host_key_retrust_at: nil, volume_powered_off_at: nil, **columns)
        settings
        text("#rebuild_state")
      end
      expect(said.()).to eq("The rebuild failed. db-1 was not changed. Details")
      lost = Run.create!(job_type: "propose", state: "failed", failure_reason: "not_queued", root: change.root, parameters: { "root" => change.root, "change_request" => change.id }, **Run.starter_columns(operator))
      expect([ said.(), said.(rebuild_identity: nil) ]).to all(eq("The console lost track of the rebuild: it may be done already. Details"))
      lost.destroy!
      expect(said.(volume_powered_off_at: Time.current)).to eq("The rebuild failed, and db-1 may be off. Details")
      expect(said.(failure: "db-1 may be powered off: the apply didn't finish", host_key_retrust_at: Time.current)).to eq("The rebuild failed, and db-1 may be off. Details")
      expect(said.(host_key_retrust_at: Time.current)).to eq("The rebuild failed partway. db-1 may be down until it is finished. Details")
      expect(said.(failure: "db-1 is gone: the apply destroyed it", host_key_retrust_at: Time.current)).to eq("The rebuild failed partway: db-1 is gone. Its volumes are kept. Details")
      dump("failed-gone")
      expect(card.at_css("#rebuild_state a")["href"]).to eq(change_request_path(change))
      expect(card.css("#rebuild_open, #rebuild_retry, #rebuild_blocked")).to be_empty
    end

    it "retries the services once the rest is done, and offers another rebuild when nothing is left to retry" do
      services!({ "docker" => { "data_root_volume" => "data" } })
      integrations!
      change = RebuildRequest.new(instance:).submit!(actor: operator)
      change.update_columns(state: "applied", services_plan_hash: "f" * 64)
      run = Runs.install_services!(change:, actor: operator)
      settings
      dump("services")
      expect(text("#rebuild_state")).to eq("Rebuilding… setting up services Details")
      run.update_columns(state: "failed", failure_reason: "exit_status")
      settings
      dump("failed-after")
      expect(text("#rebuild_state")).to start_with("db-1 was rebuilt, but its services did not start. Details")
      expect(card.at_css("form:has(#rebuild_retry)")["action"]).to eq(install_services_instance_path(instance))
      expect(card.at_css("#rebuild_open")).to be_nil
      run.update_columns(failure_reason: "needs_approval") # main's services changed since: Retry can't run them
      settings
      expect(card.at_css("#rebuild_retry")).to be_nil
      expect(card.at_css("#rebuild_open").text).to eq("Rebuild")
    end

    it "refuses the plain volumes step while the rebuild's services are installed again (review of #359)" do
      change = RebuildRequest.new(instance:).submit!(actor: operator)
      change.update_columns(state: "applied", services_plan_hash: "f" * 64)
      Runs.install_services!(change:, actor: operator)
      post mount_volumes_path(instance)
      expect(response).to redirect_to(instance_path(instance, tab: "disks"))
      expect(flash[:alert]).to eq("The volumes step wasn't started: db-1 is being rebuilt: run it once its services are applied again.")
      expect(Run.where(job_type: "volumes")).to be_empty
    end

    it "offers Retry on the card when the volumes run after the apply never started" do
      change = RebuildRequest.new(instance:).submit!(actor: operator)
      change.update_columns(state: "applied", host_key_retrust_at: Time.current)
      settings
      expect(text("#rebuild_state")).to start_with("db-1 was rebuilt, but its setup did not finish. Details")
      expect(card.at_css("#rebuild_state a")["href"]).to eq(change_request_path(change))
      expect(card.at_css("form:has(#rebuild_retry)")["action"]).to eq(rebuild_volumes_instance_path(instance))
      post rebuild_volumes_instance_path(instance), params: { change_request: "x" }
      expect(response).to redirect_to(instance_path(instance, tab: "settings", anchor: "rebuild_heading"))
    end

    it "says when it is up to date, and still offers a rebuild" do
      instance.update!(ovf_path: Image.find_by!(version: "debian13-2026-w51").ova_path)
      settings
      dump("up-to-date")
      expect(text("#rebuild .setting-state")).to eq("debian13-2026-w51 Up to date")
      expect(card.at_css("#rebuild_open")).to be_present
    end

    it "shows a short reason in the button's place when it can't be rebuilt, linked to where it is dealt with" do
      instance.update!(protected: true)
      settings
      dump("protected")
      expect(text("#rebuild_blocked")).to eq("Protected: can't be rebuilt")
      expect(card.css("#rebuild_open, #rebuild_line")).to be_empty
      open_dialog
      expect(dialog).to be_nil
      rebuild
      expect(response).to have_http_status(:unprocessable_content)
      expect(dialog.at_css("[role=alert]").text.squish).to eq("Nothing was done. Protected: can't be rebuilt.")
      expect(dialog.at_css("button[type=submit]")).to be_nil

      instance.update!(protected: false, disk_count: 3)
      settings
      expect(card.at_css("#rebuild_blocked a")["href"]).to eq(instance_path(instance, tab: "disks"))
      instance.update!(disk_count: 2)
      Integration.for("vm_access").destroy!
      settings
      expect(text("#rebuild_blocked")).to eq("Set up Instance access first")
      expect(card.at_css("#rebuild_blocked a")["href"]).to eq(edit_integration_path("vm_access"))
      vm_access!
      instance.update!(guest_id: "otherGuest", ovf_path: nil)
      settings
      expect(text("#rebuild")).to eq("Image Unknown No image for its operating system")
      Image.update_all(promoted_at: nil)
      allow(VmRequest).to receive(:image).and_return({ label: "x", ovf_path: "relative.ova" })
      instance.update!(guest_id: "debian11_64Guest", ovf_path: old_image)
      settings
      expect(text("#rebuild_blocked")).to eq("Promote an image first")
      expect(card.at_css("#rebuild_blocked a")["href"]).to eq(images_path)
      open = ChangeRequest.create!(root: "legacy/fleet", title: "Resize db-1", kind: "resize", state: "waiting_for_approval", files: [ { "write" => values } ], **ChangeRequest.requested_by(operator))
      Image.find_by!(version: "debian13-2026-w51").update!(promoted_at: Time.current)
      allow(VmRequest).to receive(:image).and_call_original
      settings
      expect(text("#rebuild_blocked")).to eq("After the resize")
      open.update_columns(kind: "volume_grow", volume_path: data["path"])
      settings
      expect(text("#rebuild_blocked")).to eq("Finish the open change first")
      expect(card.at_css("#rebuild_blocked a")["href"]).to eq(change_request_path(open))
      # Asked for again from a page opened before its backup started.
      open.update_columns(state: "rejected")
      run = Runs.start_once!("backup_now", tenant: "legacy/fleet", name: "db-1", actor: operator, rebuild: "rebuild")
      rebuild
      expect(dialog.at_css("[role=alert]").text.squish).to eq("Nothing was done. Being backed up for a rebuild.")
      expect(dialog.at_css("[role=alert] a")["href"]).to eq(run_path(run))
    end
  end

  describe "with data on the system disk" do
    before { services!({ "docker" => {}, "postgres" => { "data_volume" => "data" } }) }

    it "lists it, asks for the name typed, and records the confirmation on the change, which the change page shows and approval checks again" do
      settings
      dump("card-lost")
      expect(text("#rebuild_line")).to eq("Volumes are kept. Docker's data is not.")
      open_dialog
      dump("dialog-lost")
      expect(text("#rebuild_data_lost")).to eq("Docker's data is on the system disk and will be lost.")
      expect(dialog.at_css("form")["data-confirm-name-expected-value"]).to eq("db-1")
      expect(dialog.at_css("input[name=confirm_name]")).to be_present
      expect(dialog.at_css("button[type=submit]")["class"]).to eq("btn-danger")
      rebuild
      expect(response).to have_http_status(:unprocessable_content)
      expect(dialog.at_css("[role=alert]").text).to include("Type db-1 to confirm that rebuilding loses the data on its system disk.")
      # The dialog's list comes with the form: what it showed is what is confirmed (review of #359).
      expect(dialog.css("input[name='confirmed_data[]']").map { _1["value"] }).to eq([ "Docker data root" ])
      rebuild(confirm_name: "db-1")
      expect(dialog.at_css("[role=alert]").text).to include("Docker data root is on the system disk too, which the confirmation didn't cover")
      rebuild(confirm_name: "db-1", confirmed_data: [ "Docker data root" ])
      change = ChangeRequest.find_by!(kind: "rebuild")
      expect(change.rebuild_data_lost).to eq([ "Docker data root" ])

      change.update_columns(state: "waiting_for_approval", plan_hash: "p" * 64, head_sha: "b" * 40)
      get change_request_path(change)
      expect(page.at_css("h1").text).to eq("Rebuild db-1")
      expect(page.at_css("#rebuild_data_lost").text).to eq("Docker data root will be lost.")
      expect(page.at_css("#change_notice")).to be_nil

      InstanceService.update_all(services: { "docker" => {}, "postgres" => {} })
      get change_request_path(change)
      expect(page.at_css("#approve_change")).to be_nil
      expect(page.at_css("#change_notice .now").text).to start_with("PostgreSQL data directory is on the system disk now")
      post approve_change_request_path(change), params: { plan_hash: "p" * 64, second_factor_code: totp_code(secret) }
      expect(response).to redirect_to(change_request_path(change))
      expect(flash[:alert]).to start_with("Nothing was approved: PostgreSQL data directory is on the system disk now")
      expect(change.reload.state).to eq("waiting_for_approval")
    end

    it "never says data is kept without volumes, and nothing at all with neither" do
      ChangeRequest.find_by!(title: "Request db-1").update_columns(files: [ { "write" => values.except("volumes") } ])
      instance.update!(disk_count: 1)
      InstanceService.update_all(services: { "docker" => {}, "postgres" => {} })
      open_dialog
      expect(text("#rebuild_line")).to eq("Docker's and PostgreSQL's data is not kept.")
      expect(text("#rebuild_data_lost")).to eq("Docker's and PostgreSQL's data is on the system disk and will be lost.")
      expect(kept).to eq([ "Name and DNS", "Services and their settings" ])
      InstanceService.delete_all
      settings
      expect(card.at_css(".setting-foot")).to be_nil
    end
  end

  # UBI-REQUEST: its image isn't one the console knows, so its guest ID picks the rebuild's (review of #632).
  describe "and the system said by hand" do
    let(:chosen) { ->(family) { post(choose_system_instance_path(instance), params: { family: }) && instance.reload.family } }
    let(:change) { ChangeRequest.find_by!(kind: "rebuild") }

    before { instance.update!(ovf_path: "/rails/storage/images/other/other.ova") }

    def held!
      settings
      expect(text("#system_blocked")).to eq("After the rebuild")
      get instance_path(instance, tab: "settings", dialog: "system")
      expect(page.at_css("#system_open, #system_dialog")).to be_nil
      expect(chosen.("ubuntu2604")).to be_nil
      expect(flash[:alert]).to eq("Nothing was saved: db-1 is being rebuilt. Try again after the rebuild.")
    end

    it "can't be said from the backup before a rebuild until its last run is done" do
      services!({ "postgres" => { "data_volume" => "data" }, "backup_agent" => { "method" => "pg_dump", "databases" => [ "app" ], "interval" => "weekly", "at" => "03:00" } })
      integrations!
      rebuild(confirm_name: "db-1")
      backup = Run.find_by!(job_type: "backup_now")
      held!
      backup.update!(state: "succeeded", finished_at: Time.current)
      RebuildRequest.new(instance: instance.reload, confirm_name: "db-1", confirmed: RebuildRequest.new(instance:).data_on_system_disk).submit!(actor: operator)
      %w[proposing waiting_for_approval applying].each do |state|
        change.update_columns(state:, approved_plan_hash: ("f" * 64 if state == "applying"))
        held!
      end
      change.update_columns(state: "failed", merge_sha: "d" * 40, merged_at: Time.current) # finished by Plan again
      held!
      change.update_columns(state: "applied")
      Run.create!(job_type: "volumes", state: "queued", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1", "change_request" => change.id }, **Run.starter_columns(operator))
      held!
      Run.find_by!(job_type: "volumes").update!(state: "succeeded", finished_at: Time.current)
      expect(chosen.("ubuntu2604")).to eq("ubuntu2604")
    end

    it "waits its turn behind a request being opened" do
      steps = []
      allow(RequestLock).to receive(:take).and_wrap_original { |original| (steps << :lock) && original.call }
      allow(RebuildRequest).to receive(:rebuild_refusal).and_wrap_original { |original, *args| (steps << :look) && original.call(*args) }
      expect(instance.choose_system!("ubuntu2604", actor: operator)).to be(true)
      expect(steps).to eq(%i[lock look])
      rebuild
      expect(ChangeRequest.where(kind: "rebuild")).to be_empty
    end

    it "stops a rebuild that was checked before the system was said, and opens once that was done" do
      request = RebuildRequest.new(instance: Instance.find(instance.id))
      allow(RequestLock).to receive(:take).and_wrap_original do |original|
        original.call
        instance.update_columns(family: "ubuntu2604", family_by_hand: true) # by the request it waited for
      end
      expect(request.submit!(actor: operator)).to be_nil
      expect(request.errors[:base]).to eq([ "db-1 is said to run Ubuntu 26.04 LTS, but its guest ID is Debian 13's: it can't be rebuilt until they agree." ])
      expect(ChangeRequest.where(kind: "rebuild")).to be_empty
    end

    it "stops a failed rebuild that is planned again, at its approval" do
      rebuild
      change.update_columns(state: "failed", pr_number: 42, replan_head_sha: "b" * 40)
      expect(chosen.("ubuntu2604")).to eq("ubuntu2604")
      expect(change.reload.plan_again!(actor: operator)).to be(true)
      change.update_columns(state: "waiting_for_approval", plan_hash: "f" * 64, head_sha: "b" * 40, base_sha: "a" * 40)
      said = "db-1 is said to run Ubuntu 26.04 LTS, and this rebuild would put Debian 13 on it. Reject this change."
      get change_request_path(change)
      expect(text("#change_notice")).to include(said)
      post approve_change_request_path(change), params: { plan_hash: "f" * 64, second_factor_code: totp_code(secret) }
      expect(flash[:alert]).to eq("Nothing was approved: #{said}")
      expect(change.reload.approve!(actor: operator, plan_hash: "f" * 64)).to be(false)
      change.update_columns(state: "rejected")
      expect(chosen.("debian13")).to eq("debian13")
      change.update_columns(state: "waiting_for_approval")
      expect(change.reload.approve!(actor: operator, plan_hash: "f" * 64)).to be(true)
    end
  end
end
