require "rails_helper"

# The Settings tab's Rebuild card (VOLUME-REBUILD, FR-7.2, ADR 0017; mockup storage.html; owner, 2026-12-21): its
# backup first when PostgreSQL's backup is on, skipped only with a fresh second factor; data on the system disk said
# and confirmed by typing the name; and the card's states. The change page re-checks that confirmation at approval.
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

  def image!(version)
    run = Run.create!(job_type: "image_build", state: "succeeded", parameters: { "family" => "debian13" }, **Run.starter_columns(operator))
    Image.create!(family: "debian13", version:, state: "built", build_run: run, built_at: 1.week.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                  ova_path: "/rails/storage/images/#{version}/#{version}.ova", promoted_at: 1.day.ago)
  end

  def services!(services)
    InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)
  end

  def integrations!
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "opsuser" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }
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
  end

  describe "with PostgreSQL's backup on" do
    before do
      services!({ "postgres" => { "data_volume" => "data" }, "backup_agent" => { "method" => "pg_dump", "databases" => [ "app" ], "interval" => "weekly", "at" => "03:00" } })
      integrations!
    end

    it "shows the images, what is kept and replaced, the backup step and its skip, and no downtime estimate" do
      settings
      expect(card.at_css("h2").text).to eq("Rebuild on the current image")
      expect(card.text.squish).to include("Running", "debian13-2026-w47", "Current", "debian13-2026-w51 Promoted", "Volumes data", "DNS name",
                                          "The instance and its 40 GB system disk", "SSH host keys",
                                          "Back up db-1's databases now (pg_dump weekly at 03:00 UTC) and wait for it to succeed. If it fails, the rebuild stops here.",
                                          "shut db-1 down cleanly", "Skip the backup (asks for your second factor and is recorded in the audit log)")
      expect(card.text).not_to match(/downtime/i)
      expect(card.at_css("fieldset[data-rebuild-skip-target='code']")).to have_attribute("disabled")
      expect(card.at_css("button[type=submit]").text).to eq("Back up and rebuild")
      expect(card.at_css("#rebuild_data_lost")).to be_nil # PostgreSQL is on its volume
      # Its MAC address is ESXi's: this one time, its address may change (owner, 2026-12-21). Once its file sets a static
      # one, every rebuild keeps it.
      expect(card.at_css("#rebuild_new_mac").text.squish).to eq("This one time, its address may change: it gets a MAC address of its own, which later rebuilds keep.")
      ChangeRequest.find_by!(title: "Request db-1").update_columns(files: [ { "write" => values.merge("mac_address" => "00:50:56:00:00:01") } ])
      settings
      expect(card.text.squish).to include("DNS name and MAC address")
      expect(card.at_css("#rebuild_new_mac")).to be_nil
    end

    it "starts the backup, which holds the instance, and shows it backing up" do
      rebuild
      run = Run.find_by!(job_type: "backup_now")
      expect(run.parameters).to eq("tenant" => "legacy/fleet", "instance" => "db-1", "rebuild" => "rebuild")
      expect(response).to redirect_to(instance_path(instance, tab: "settings", anchor: "rebuild_heading"))
      expect(flash[:notice]).to eq("Backing up db-1. The worker opens the rebuild's change once the backup succeeds.")
      expect(ChangeRequest.where(kind: "rebuild")).to be_empty
      settings
      expect(card.at_css("#rebuild_state").text.squish).to include("Backing up", "Until then, db-1 can't be changed.", "Run ##{run.id}")
      expect(card.at_css("form")).to be_nil
      expect(page.at_css("#resize").text).to include("db-1 is being backed up for a rebuild (run ##{run.id})")
      # Its failure is the card's, with the form again.
      run.update_columns(state: "failed", failure_reason: "exit_status")
      RunLog.new(run).console("Failed: A pg_dump of each database failed (op-works-backup.service: exit-code). A backup check was started.")
      settings
      expect(card.at_css("#rebuild_state").text.squish).to include("The rebuild failed: A pg_dump of each database failed", "Backup now ##{run.id}")
      expect(card.at_css("button[type=submit]").text).to eq("Back up and rebuild")
    end

    it "says why nothing started when a backup runs already" do
      Runs.back_up_now!(tenant: "legacy/fleet", name: "db-1", actor: operator)
      rebuild
      expect(response).to have_http_status(:unprocessable_content)
      expect(card.at_css("[role=alert]").text).to include("A backup of db-1 is running already: rebuild once it ends.")
    end

    it "skips the backup only with a fresh second factor, audited, opening the change at once" do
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
      expect(page.at_css("#rebuild_backup").text.squish).to eq("Backed up 21 Dec 03:04 UTC · Run ##{run.id} →")
    end
  end

  describe "without a backup" do
    it "has no backup step or skip, opens the change at once, and shows it waiting, then rebuilding" do
      settings
      expect(card.text).not_to include("Skip the backup", "Back up db-1")
      expect(card.at_css("button[type=submit]").text).to eq("Rebuild db-1")
      expect(card.at_css("[data-controller='rebuild-skip']")).to be_nil
      rebuild
      change = ChangeRequest.find_by!(kind: "rebuild")
      expect(response).to redirect_to(change_request_path(change))
      expect(flash[:notice]).to eq("Rebuilding db-1. The worker is opening the pull request and planning it.")
      settings
      expect(card.at_css("#rebuild_state").text.squish).to eq("Planning the rebuild Change ##{change.id} →")
      change.update_columns(state: "waiting_for_approval")
      settings
      expect(card.at_css("#rebuild_state").text.squish).to start_with("Waiting for approval")
      change.update_columns(state: "applying", approved_plan_hash: "f" * 64)
      settings
      expect(card.at_css("#rebuild_state").text.squish).to eq("Rebuilding Change ##{change.id} →")
      change.update_columns(state: "applied")
      run = Runs.mount_volumes!(tenant: "legacy/fleet", name: "db-1", actor: operator, change:)
      settings
      expect(card.at_css("#rebuild_state a")["href"]).to eq(run_path(run))
      run.update_columns(state: "failed", failure_reason: "exit_status")
      settings
      expect(card.at_css("#rebuild_state").text.squish).to include("The rebuild failed: A command exited with an error")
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
      expect(card.at_css("#rebuild_state").text.squish).to include("The rebuild failed: the plan would update module.db-1")
    end

    it "refuses the plain volumes step while the rebuild's services are installed again (review of #359)" do
      change = RebuildRequest.new(instance:).submit!(actor: operator)
      change.update_columns(state: "applied", services_plan_hash: "f" * 64)
      Runs.install_services!(change:, actor: operator)
      post mount_volumes_path(instance)
      expect(response).to redirect_to(disks_path(instance: "db-1"))
      expect(flash[:alert]).to eq("The volumes step wasn't started: db-1 is being rebuilt: run it once its services are applied again.")
      expect(Run.where(job_type: "volumes")).to be_empty
    end

    it "offers Retry on the card when the volumes run after the apply never started" do
      change = RebuildRequest.new(instance:).submit!(actor: operator)
      change.update_columns(state: "applied", host_key_retrust_at: Time.current)
      settings
      expect(card.at_css("#rebuild_state").text.squish).to include("The rebuild failed: its volumes run, which trusts the new instance's SSH host key, didn't start.")
      expect(card.at_css("form:has(#rebuild_retry)")["action"]).to eq(rebuild_volumes_instance_path(instance))
      post rebuild_volumes_instance_path(instance), params: { change_request: "x" }
      expect(response).to redirect_to(instance_path(instance, tab: "settings", anchor: "rebuild_heading"))
    end

    it "says when the instance runs the current image already, and shows a refusal in place of the form" do
      Image.find_by!(version: "debian13-2026-w51").update!(promoted_at: nil)
      settings
      expect(card.at_css("#rebuild_same_image").text).to eq("Already on the current image: a rebuild starts it again from it.")
      instance.update!(protected: true)
      settings
      expect(card.text.squish).to include("Can't rebuild here", "db-1 is protected: it can't be rebuilt.")
      expect(card.at_css("form")).to be_nil
      rebuild
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "with data on the system disk" do
    before { services!({ "docker" => {}, "postgres" => { "data_volume" => "data" } }) }

    it "lists it, asks for the name typed, and records the confirmation on the change, which the change page shows and approval checks again" do
      settings
      expect(card.at_css("#rebuild_data_lost").text).to eq("Docker data root is on the system disk: rebuilding loses it.")
      expect(card.at_css("input[name=confirm_name]")).to be_present
      rebuild
      expect(response).to have_http_status(:unprocessable_content)
      expect(card.at_css("[role=alert]").text).to include("Type db-1 to confirm that rebuilding loses the data on its system disk.")
      # The card's list comes with the form: what it showed is what is confirmed (review of #359).
      expect(card.css("input[name='confirmed_data[]']").map { _1["value"] }).to eq([ "Docker data root" ])
      rebuild(confirm_name: "db-1")
      expect(card.at_css("[role=alert]").text).to include("Docker data root is on the system disk too, which the confirmation didn't cover")
      rebuild(confirm_name: "db-1", confirmed_data: [ "Docker data root" ])
      change = ChangeRequest.find_by!(kind: "rebuild")
      expect(change.rebuild_data_lost).to eq([ "Docker data root" ])

      change.update_columns(state: "waiting_for_approval", plan_hash: "p" * 64, head_sha: "b" * 40)
      get change_request_path(change)
      expect(page.at_css("#rebuild_approve").text).to include("shuts db-1 down cleanly and applies the merged commit, which replaces it")
      expect(page.at_css("#rebuild_data_lost").text).to eq("Docker data root is on the system disk: rebuilding loses it, as confirmed when the change opened.")
      expect(page.at_css("#rebuild_unconfirmed")).to be_nil

      InstanceService.update_all(services: { "docker" => {}, "postgres" => {} })
      get change_request_path(change)
      expect(page.at_css("#rebuild_unconfirmed").text).to start_with("PostgreSQL data directory is on the system disk now")
      post approve_change_request_path(change), params: { plan_hash: "p" * 64, second_factor_code: totp_code(secret) }
      expect(response).to redirect_to(change_request_path(change))
      expect(flash[:alert]).to start_with("Nothing was approved: PostgreSQL data directory is on the system disk now")
      expect(change.reload.state).to eq("waiting_for_approval")
    end
  end
end
