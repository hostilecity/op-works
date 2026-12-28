require "rails_helper"

# Rebuild on the current image, volumes kept (VOLUME-REBUILD, FR-7.2, ADR 0017): what may be rebuilt, and the change it
# opens. The plan's checks are Runs::TerraformPlan's and the jobs' (rebuild_jobs_spec).
RSpec.describe RebuildRequest do
  include ActiveJob::TestHelper

  let(:old_image) { "/rails/storage/images/debian13-2026-w47/debian13-2026-w47.ova" }
  let(:new_image) { "/rails/storage/images/debian13-2026-w51/debian13-2026-w51.ova" }
  let(:data) { { "name" => "data", "size_gb" => 10, "unit" => 1, "path" => "volumes/db-1/data.vmdk" } }
  let(:values) do
    { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
      "image_ovf" => old_image, "disk_uuid" => true, "volumes" => [ data ] }
  end
  let(:operator) { create(:operator) }
  let!(:instance) do
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40,
                     guest_id: "debian11_64Guest", ovf_path: old_image, disk_count: 2, mac_address: mac)
  end
  let(:mac) { "00:0c:29:aa:bb:cc" }
  let!(:requested) do
    ChangeRequest.create!(root: "legacy/fleet", title: "Request db-1", state: "applied", files: [ { "write" => values } ], merge_sha: "c" * 40, merged_at: 1.day.ago,
                          **ChangeRequest.requested_by(operator))
  end

  def image!(version, promoted: true)
    run = Run.create!(job_type: "image_build", state: "succeeded", parameters: { "family" => "debian13" }, **Run.starter_columns(operator))
    Image.create!(family: "debian13", version:, state: "built", build_run: run, built_at: 1.week.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                  ova_path: "/rails/storage/images/#{version}/#{version}.ova", promoted_at: (1.day.ago if promoted))
  end

  def services!(services)
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)
  end

  def refusal = described_class.new(instance: instance.reload).refusal

  before do
    image!("debian13-2026-w51")
    vm_access!
  end

  it "opens a change that writes its file again with the current image and its marker set to the change's own id, volumes as they are" do
    expect(described_class.new(instance:).new_mac?).to be(true)
    change = described_class.new(instance:).submit!(actor: operator)
    expect(change).to have_attributes(kind: "rebuild", root: "legacy/fleet", title: "Rebuild db-1 in fleet (Legacy) on debian13-2026-w51", state: "proposing")
    # Its MAC address was ESXi's: this first rebuild gives it a static one of its own (owner, 2026-12-21).
    assigned = MacAddress.sole
    expect(assigned).to have_attributes(address: "00:50:56:00:00:01", tenant: "legacy/fleet", instance_name: "db-1")
    expect(change.files).to eq([ { "write" => values.merge("image_ovf" => new_image, "rebuild" => change.id.to_s, "mac_address" => assigned.address) } ])
    content = change.file_operations.sole.last.content
    expect(content).to include(%(  rebuild          = "#{change.id}"\n  mac_address      = "#{assigned.address}"\n), %(ovf_path         = "#{new_image}"), "prevent_destroy = true")
    expect(Run.order(:id).last).to have_attributes(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => change.id })
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).last.changeset).to include("image" => new_image)
    # A second marker is another id: no two rebuilds write the same one.
    change.update!(state: "rejected")
    expect(described_class.new(instance: instance.reload).submit!(actor: operator).files.sole.dig("write", "rebuild")).not_to eq(change.id.to_s)
  end

  it "keeps the static MAC address its file sets, giving out none (owner, 2026-12-21)" do
    requested.update_columns(files: [ { "write" => values.merge("mac_address" => "00:50:56:00:00:2a") } ])
    expect(described_class.new(instance:).new_mac?).to be(false)
    change = described_class.new(instance:).submit!(actor: operator)
    expect(change.files.sole.dig("write", "mac_address")).to eq("00:50:56:00:00:2a")
    expect(MacAddress.count).to eq(0)
  end

  it "is refused, opening nothing, once every static MAC address is given out" do
    MacAddress.create!(number: MacAddress::LAST, address: MacAddress.address_for(MacAddress::LAST), tenant: "web", instance_name: "z")
    request = described_class.new(instance:)
    expect(request.submit!(actor: operator)).to be_nil
    expect(request.errors[:base]).to eq([ "Every static MAC address from 00:50:56:00:00:00 to 00:50:56:3f:ff:ff is given out: nothing was opened." ])
    expect(ChangeRequest.where(kind: "rebuild")).to be_empty
  end

  it "takes the family's promoted image, its configured default before any, and refuses without one" do
    expect(described_class.new(instance:).image).to eq(label: "debian13-2026-w51", ovf_path: new_image)
    Image.update_all(promoted_at: nil)
    expect(described_class.new(instance:).image).to be_nil # none configured
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ label: "first", ovf_path: old_image })
    expect(described_class.new(instance:).image).to eq(label: "first", ovf_path: old_image)
    instance.update!(guest_id: "otherGuest")
    expect(refusal).to eq("db-1's OS family isn't known: there is no current image to rebuild it on.")
    allow(VmRequest).to receive(:image).and_return({ label: "x", ovf_path: "relative.ova" })
    instance.update!(guest_id: "debian11_64Guest")
    expect(refusal).to eq("x isn't a console image: rebuild once one is promoted.")
  end

  # UBI-REQUEST: what a person said never picks the image.
  it "is refused when the system said by hand isn't its image's, or its guest ID's" do
    instance.choose_system!("debian13", actor: operator)
    expect(refusal).to be_nil
    instance.choose_system!("ubuntu2604", actor: operator)
    expect(described_class.new(instance:).family).to eq("debian13")
    expect(refusal).to eq("db-1 is said to run Ubuntu 26.04 LTS, but its guest ID is Debian 13's: it can't be rebuilt until they agree.")
    expect(described_class.new(instance:).submit!(actor: operator)).to be_nil
    instance.choose_system!("debian13", actor: operator) # corrected
    expect(refusal).to be_nil
    instance.choose_system!("ubuntu2604", actor: operator)
    image!("debian13-2026-w47")
    expect(refusal).to include("but its image is Debian 13's")
    expect(described_class.new(instance:).blocked.short).to eq("Said to run Ubuntu 26.04 LTS, but its image is Debian 13's")
    expect(ChangeRequest.where(kind: "rebuild")).to be_empty
    instance.update!(family: nil)
    expect(refusal).to be_nil
  end

  it "is refused for an instance it can't rebuild, saying why" do
    expect(refusal).to be_nil
    instance.update!(in_state: false)
    expect(refusal).to eq("db-1 isn't created yet: rebuild it once main is applied.")
    instance.update!(in_state: true, protected: true)
    expect(refusal).to eq("db-1 is protected: it can't be rebuilt. Unprotect it first (an audited change).")
    instance.update!(protected: false, disk_count: 3)
    expect(refusal).to eq("db-1 has disks its file doesn't declare: rebuild it in a pull request.")
    instance.update!(disk_count: 2)
    vm_access!(state: "failed") # its new disk would let the console in with this key alone
    expect(refusal).to eq("Instance access failed its last test, so the console couldn't sign in to the instance. Set it up in Settings, Integrations, then rebuild db-1.")
    vm_access!
    # A static MAC address outside ESXi's range, which ESXi refuses at power-on (owner, 2026-12-21).
    requested.update_columns(files: [ { "write" => values.merge("mac_address" => mac) } ])
    expect(refusal).to eq("Its file sets the MAC address #{mac}, outside ESXi's static range: ESXi wouldn't power the new instance on. Fix it in a pull request, then rebuild.")
    requested.update_columns(files: [ { "write" => values.except("image_ovf").merge("disk_label" => "Hard disk 1") } ])
    expect(refusal).to eq("db-1 wasn't created from an image (imported or moved): there is no image to rebuild it from.")
    requested.update_columns(files: [ { "write" => values.except("dns_zone") } ])
    expect(refusal).to start_with("Its file is hand-written")
  end

  it "is refused while another change holds the instance or its services" do
    requested.update!(files: [ { "write" => values } ])
    open = ChangeRequest.create!(root: "legacy/fleet", title: "Grow data", state: "waiting_for_approval", kind: "volume_grow", volume_path: data["path"],
                                 files: [ { "write" => values.merge("volumes" => [ data.merge("size_gb" => 20) ]) } ], **ChangeRequest.requested_by(operator))
    expect(refusal).to eq("db-1 already has a change waiting (##{open.id}): finish it first.")
    expect(described_class.new(instance:).submit!(actor: operator)).to be_nil
    open.update!(state: "applied")
    services!({})
    services = ChangeRequest.create!(root: "legacy/fleet", title: "Services", kind: "services", state: "waiting_for_approval",
                                     files: [ { "services" => { "name" => "db-1", "services" => { "docker" => {} } } } ], **ChangeRequest.requested_by(operator))
    expect(refusal).to eq("Change ##{services.id} for db-1's services is still open: finish it first.")
    services.update!(state: "rejected")
    move = instance_double(ChangeRequest, id: 7, kind: "move")
    allow(ChangeRequest).to receive(:untidy_move_of).with("db-1").and_return(move)
    expect(refusal).to start_with("db-1's move (#7) still has its import and removed files on main")
    allow(ChangeRequest).to receive(:pending_tidy_for).with("db-1").and_return(move)
    expect(refusal).to eq("db-1's move's tidy change (#7) is still open: apply it first.")
    expect(described_class.new(instance:).blocked).to have_attributes(short: "[Finish its move] first", target: move)
    # Another instance's move holds the tenant.
    allow(ChangeRequest).to receive_messages(pending_tidy_for: nil, untidy_move_of: nil, hold_refusal: "Tenant fleet is held by move #7 (web): resume or finish it first.")
    allow(RootHold).to receive(:on).and_return(instance_double(RootHold, change_request: move))
    expect(described_class.new(instance:).blocked).to have_attributes(message: start_with("Tenant fleet is held"), short: "[Finish the move under way] first", target: move)
  end

  it "asks for the name typed when a service keeps data on the system disk, which the rebuild makes again, and records what it confirmed" do
    services!({ "docker" => {}, "postgres" => { "data_volume" => "data" } })
    request = described_class.new(instance:)
    expect(request.refusal).to be_nil
    expect(request.data_on_system_disk).to eq([ "Docker data root" ])
    expect(request.submit!(actor: operator)).to be_nil
    expect(request.errors[:base]).to eq([ "Type db-1 to confirm that rebuilding loses the data on its system disk." ])
    # Only what the card listed is confirmed (review of #359): the labels it showed come with the form.
    unlisted = described_class.new(instance:, confirm_name: "db-1", confirmed: [ "PostgreSQL data directory" ])
    expect(unlisted.submit!(actor: operator)).to be_nil
    expect(unlisted.errors[:base]).to eq([ "Docker data root is on the system disk too, which the confirmation didn't cover: look again, then rebuild." ])
    change = described_class.new(instance:, confirm_name: " db-1\u00a0", confirmed: [ " Docker data root ", 7, "" ]).submit!(actor: operator)
    expect(change.rebuild_data_lost).to eq([ "Docker data root" ])
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).last.changeset).to include("backup" => "none", "data_lost" => [ "Docker data root" ])
    expect(change.rebuild_unconfirmed).to be_nil
    InstanceService.update_all(services: { "docker" => {}, "postgres" => {} })
    expect(described_class.new(instance:).data_on_system_disk).to eq([ "Docker data root", "PostgreSQL data directory" ])
    expect(change.rebuild_unconfirmed).to start_with("PostgreSQL data directory is on the system disk now")
    InstanceService.update_all(services: { "docker" => { "data_root_volume" => "data" }, "postgres" => { "data_volume" => "data" } })
    change.update!(state: "rejected")
    expect(described_class.new(instance: instance.reload, confirmed: [ "Docker data root" ]).submit!(actor: operator).tap { _1.update!(state: "rejected") }.rebuild_data_lost).to be_nil # nothing to confirm
    StoredCatalog.delete_all
    expect(refusal).to eq("Its services can't be checked until a plan records the catalog from main: Refresh on Instances, then rebuild.")
    InstanceService.delete_all
    expect(refusal).to be_nil
  end

  it "refuses the console's own instance" do
    allow(MoveRequest).to receive(:console_vm?).and_return(true)
    expect(refusal).to eq("db-1 runs the console: rebuilding it would stop the worker mid-apply.")
  end

  describe "its backup (owner, 2026-12-21)" do
    def backup!(method)
      services!({ "postgres" => { "data_volume" => "data" }, "backup_agent" => { "method" => method, "databases" => [ "app" ] } })
    end

    def integrations!
      vm_access!(user: "opsuser")
      Integration.transaction { Integration.for("backup_bucket").change!(settings: { bucket: "backups-example" }, secret: BackupBundle.credential, actor: operator) }
    end

    it "is the instance's PostgreSQL backup, by pg_dump or pgBackRest" do
      expect(described_class.new(instance:).backup?).to be(false)
      backup!("pg_dump")
      expect(described_class.backup?(instance)).to be(true)
      InstanceService.update_all(services: { "backup_agent" => { "method" => "pgbackrest" } })
      expect(described_class.backup?(instance)).to be(true)
      InstanceService.update_all(services: { "backup_agent" => { "method" => "none" } })
      expect(described_class.backup?(instance)).to be(false)
      InstanceService.update_all(services: { "backup_agent" => "pg_dump" }, state: "generated")
      expect(described_class.backup?(instance)).to be(false)
      InstanceService.update_all(services: { "backup_agent" => { "method" => "pg_dump" } }, state: "edited")
      expect(described_class.backup?(instance)).to be(false)
    end

    it "starts the backup run, which holds the instance and its volumes until it ends" do
      backup!("pg_dump")
      request = described_class.new(instance:)
      expect(request.back_up!(actor: operator)).to be_nil
      expect(request.errors[:base]).to eq([ "Set up Instance access and the Backup bucket in Settings, Integrations first." ])
      integrations!
      run = described_class.new(instance:).back_up!(actor: operator)
      expect(run).to have_attributes(job_type: "backup_now", state: "queued", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1", "rebuild" => "rebuild" })
      expect(described_class.backing_up(instance)).to eq(run)
      held = "db-1 is being backed up for a rebuild (run ##{run.id}): change it once the rebuild's change is open, or the backup has failed."
      expect([ ResizeRequest.new(instance:).refusal, RetireRequest.new(instance:).refusal, ServicesRequest.new(instance:).refusal ]).to eq([ held ] * 3)
      expect(MoveRequest.new(instance:, target: nil).refusal).to eq(held)
      expect(refusal).to eq("db-1 is being backed up for a rebuild already (run ##{run.id}): the worker opens the change once the backup succeeds.")
      expect(described_class.new(instance:, gate: run).refusal).to be_nil # the worker opening it from that run
      again = described_class.new(instance:)
      expect(again.back_up!(actor: operator)).to be_nil
      expect(again.errors[:base].sole).to start_with("db-1 is being backed up for a rebuild already")

      run.update_columns(state: "failed", failure_reason: "exit_status")
      expect([ described_class.backing_up(instance), described_class.hold_refusal(instance), ResizeRequest.new(instance:).refusal ]).to eq([ nil, nil, nil ])
      Runs.back_up_now!(tenant: "legacy/fleet", name: "db-1", actor: operator) # a plain Back up now holds nothing, but is a backup running
      expect(described_class.hold_refusal(instance)).to be_nil
      busy = described_class.new(instance:)
      expect(busy.back_up!(actor: operator)).to be_nil
      expect(busy.errors[:base]).to eq([ "A backup of db-1 is running already: rebuild once it ends." ])
    end

    it "carries the typed name and what the card listed to the run, and is refused without a backup to take" do
      backup!("pg_dump")
      integrations!
      InstanceService.update_all(services: { "docker" => {}, "postgres" => { "data_volume" => "data" }, "backup_agent" => { "method" => "pg_dump" } })
      expect(described_class.new(instance:, confirm_name: "nope").back_up!(actor: operator)).to be_nil
      expect(described_class.new(instance:, confirm_name: "db-1").back_up!(actor: operator)).to be_nil # the card's list didn't come
      run = described_class.new(instance:, confirm_name: "db-1", confirmed: [ "Docker data root" ]).back_up!(actor: operator).tap { _1.update_columns(state: "succeeded") }
      digest = described_class.confirmed_digest([ "Docker data root" ])
      expect(run.parameters).to include("confirm_name" => "db-1", "confirmed_data" => digest)
      expect(digest).to match(/\Ad[0-9a-f]{62}\z/)
      expect(described_class.confirmed_digest([])).to be_nil
      # Opened from the run: the list is the one confirmed, or nothing is opened.
      expect(described_class.new(instance:, confirm_name: "db-1", confirmed_digest: digest, gate: run)).to be_valid
      InstanceService.update_all(services: { "docker" => {}, "postgres" => {}, "backup_agent" => { "method" => "pg_dump" } })
      moved = described_class.new(instance:, confirm_name: "db-1", confirmed_digest: digest, gate: run)
      expect(moved).not_to be_valid
      expect(moved.errors[:base].sole).to start_with("Docker data root and PostgreSQL data directory are on the system disk too")
      InstanceService.update_all(services: {})
      none = described_class.new(instance:)
      expect(none.back_up!(actor: operator)).to be_nil
      expect(none.errors[:base]).to eq([ "db-1 has no PostgreSQL backup on main: rebuild it without one." ])
    end

    it "is audited as skipped when the backup is skipped" do
      backup!("pg_dump")
      described_class.new(instance:).submit!(actor: operator, skipped: true)
      expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).last.changeset).to include("backup" => "skipped")
    end
  end

  describe "#status, for the Rebuild card" do
    def gate!(state)
      Run.create!(job_type: "backup_now", state:, root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1", "rebuild" => "rebuild" },
                  **Run.starter_columns(operator))
    end

    def status = described_class.new(instance: instance.reload).status

    it "follows the backup, the change and the runs after it" do
      expect(status).to be_nil
      gate = gate!("running")
      expect(status).to have_attributes(state: :backing_up, run: gate)
      gate.update_columns(state: "failed", failure_reason: "exit_status")
      expect(status).to have_attributes(state: :failed, run: gate, message: "A command exited with an error")
      RunLog.new(gate).console("Failed: A pg_dump of each database failed.")
      expect(status.message).to eq("A pg_dump of each database failed.")

      travel 1.second
      change = described_class.new(instance:).submit!(actor: operator)
      expect(status).to have_attributes(state: :waiting, change:)
      change.update_columns(state: "applying", approved_plan_hash: "f" * 64)
      expect(status.state).to eq(:rebuilding)
      change.update_columns(state: "failed", failure: "the plan would update module.db-1")
      expect(status).to have_attributes(state: :failed, message: "the plan would update module.db-1")
      change.update_columns(state: "applied")
      expect(status).to be_nil
      volumes = Run.create!(job_type: "volumes", state: "running", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1", "change_request" => change.id },
                            **Run.starter_columns(operator))
      expect(status).to have_attributes(state: :rebuilding, run: volumes)
      volumes.update_columns(state: "failed", failure_reason: "exit_status")
      expect(status).to have_attributes(state: :failed, run: volumes, message: volumes.failure_text)
      volumes.update_columns(state: "succeeded")
      expect(status).to be_nil
      change.update_columns(state: "rejected")
      expect(status).to be_nil
    end

    it "says when the volumes run after an apply never started, and offers its Retry while the new key isn't trusted or the run failed" do
      change = described_class.new(instance:).submit!(actor: operator)
      change.update_columns(state: "applied", host_key_retrust_at: Time.current)
      expect(status).to have_attributes(state: :failed, change:, run: nil, message: "its volumes run, which trusts the new instance's SSH host key, didn't start.")
      expect(described_class.retry_change(instance, change.id)).to eq(change)
      expect(described_class.retry_change(instance, change.id + 1)).to be_nil
      volumes = Run.create!(job_type: "volumes", state: "running", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1", "change_request" => change.id },
                            **Run.starter_columns(operator))
      expect(described_class.retry_change(instance, change.id)).to be_nil # under way
      volumes.update_columns(state: "failed", failure_reason: "exit_status")
      change.update_columns(host_key_retrust_at: nil)
      expect(described_class.retry_change(instance, change.id)).to eq(change)
      volumes.update_columns(state: "succeeded")
      expect(described_class.retry_change(instance, change.id)).to be_nil
      change.update_columns(state: "failed")
      expect(described_class.retry_change(instance, change.id)).to be_nil
      expect(described_class.retry_change(Instance.new(tenant: "legacy/fleet", name: "gone"), change.id)).to be_nil
    end

    it "shows only this instance's rebuilds and backups, not an earlier one's of the same name (review of #359)" do
      earlier = described_class.new(instance:).submit!(actor: operator)
      earlier.update_columns(state: "failed", failure: "an earlier instance's")
      gate!("running").update_columns(state: "failed", failure_reason: "exit_status")
      expect(status).to have_attributes(state: :failed)
      travel 1.second
      # Retired and requested again since: a new instance of the name.
      ChangeRequest.create!(root: "legacy/fleet", title: "Request db-1", state: "applied", files: [ { "write" => values } ], merge_sha: "d" * 40, merged_at: Time.current,
                            **ChangeRequest.requested_by(operator))
      expect(status).to be_nil
    end
  end

  describe ".busy_refusal, for PostgreSQL's restore, upgrade and maintenance" do
    it "refuses while the rebuild's backup runs, its change is open, or its runs after the apply go on" do
      expect(described_class.busy_refusal(instance)).to be_nil
      gate = Run.create!(job_type: "backup_now", state: "running", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1", "rebuild" => "rebuild" },
                         **Run.starter_columns(operator))
      expect(described_class.busy_refusal(instance)).to start_with("db-1 is being backed up for a rebuild")
      gate.update_columns(state: "succeeded")
      change = described_class.new(instance:).submit!(actor: operator)
      expect(described_class.busy_refusal(instance)).to eq("db-1's rebuild (change ##{change.id}) is open: run it once the rebuild is done.")
      change.update_columns(state: "applied")
      Run.create!(job_type: "service_install", state: "queued", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "change_request" => change.id },
                  **Run.starter_columns(operator))
      expect(described_class.busy_refusal(instance)).to eq("db-1 is being rebuilt: run it once its services are applied again.")
      Run.update_all(state: "succeeded")
      expect(described_class.busy_refusal(instance)).to be_nil
    end

    it "refuses while maintenance is switched on its tunnel, but not for a switch that waits its turn" do
      switch = Run.create!(job_type: "maintenance", state: "queued", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1", "app" => "web-1", "turn" => "on" },
                           **Run.starter_columns(operator))
      expect(described_class.busy_refusal(instance)).to be_nil
      switch.update_columns(state: "running")
      expect(described_class.busy_refusal(instance)).to eq("maintenance is being switched on db-1's tunnel (run ##{switch.id}): run it once that's done.")
      switch.update_columns(parameters: switch.parameters.merge("instance" => "tunnel-1", "app" => "db-1"))
      expect(described_class.busy_refusal(instance)).to be_nil # on another's tunnel, which leaves this one alone
      switch.update_columns(root: "shop", parameters: switch.parameters.merge("tenant" => "shop", "instance" => "db-1"))
      expect(described_class.busy_refusal(instance)).to be_nil # nor on one of its name in another tenant
    end
  end
end
