require "rails_helper"

# Grow and Delete an unattached volume on the Disks screen (VOLUME-DISKS part 3, FR-7.1, ADR 0017; mockup
# disks-dialogs.html#grow and #delete, disks-states.html "Changes waiting"), the requests' own refusals, and an attached
# volume's Grow posted by a page from before the tab (INSTANCE-DISKS-TAB; instance_disks_spec.rb has the tab's).
RSpec.describe "Disks: grow and delete volumes", :signed_in, type: :request do
  let(:values) do
    { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 60, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
      "image_ovf" => "/rails/storage/images/debian13-2026-w47.ova", "disk_uuid" => true }
  end
  let(:data) { { "name" => "data", "size_gb" => 100, "unit" => 1, "path" => "volumes/db-1/data.vmdk" } }
  let(:logs) { { "name" => "logs", "size_gb" => 10, "unit" => 2, "path" => "volumes/db-1/logs.vmdk" } }
  let!(:db) { Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 60, disk_count: 3) }
  let(:secret) { enrol_second_factor(operator).first }

  def volume!(name, path:, instance: nil, file: nil, **sizes)
    Volume.create!(tenant: "legacy/fleet", address: "vsphere_virtual_disk.#{path.split('/')[1]}_#{name}", path:, name:, instance_name: instance, attached_to: instance,
                   volumes_file: file, observed_at: Time.current, **{ declared_gb: 50, recorded_gb: 50, real_gb: 50 }.merge(sizes))
  end

  let!(:db_data) { volume!("data", path: data["path"], instance: "db-1", declared_gb: 100, recorded_gb: 100, real_gb: 100) }
  let!(:db_logs) { volume!("logs", path: logs["path"], instance: "db-1", declared_gb: 10, recorded_gb: 10, real_gb: 10) }
  let!(:kept) { volume!("data", path: "volumes/web-old/data.vmdk", file: "web-old") }
  let!(:kept_logs) { volume!("logs", path: "volumes/web-old/logs.vmdk", file: "web-old", declared_gb: 3, recorded_gb: 3, real_gb: 3) }

  before do
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 1000, set_by_label: "owner@example.com")
    ChangeRequest.create!(root: "legacy/fleet", title: "Request db-1", state: "applied", files: [ { "write" => values.merge("volumes" => [ data, logs ]) } ], merge_sha: "c" * 40,
                          merged_at: 1.day.ago, **ChangeRequest.requested_by(operator))
  end

  def page = Nokogiri::HTML(response.body)

  def dialog = page.at_css("dialog#volume_change_dialog")

  def grow(volume, size, **params) = post grow_volume_path(volume), params: { volume_change_request: { size_gb: size } }.merge(params)

  def delete(volume, name: volume.name, code: totp_code(secret)) = post delete_volume_path(volume), params: { confirm_name: name, second_factor_code: code }

  describe "Grow" do
    it "opens over the list for an unattached volume, and at its instance's tab for an attached one" do
      get disks_path(grow_volume: kept.id, q: "web-old")
      expect(dialog.at_css("h2").text).to eq("Grow data")
      expect(dialog.text).to include("data, unattached, volumes/web-old/data.vmdk, now 50 GB.", "Needs approval")
      expect(dialog["data-drawer-close-url-value"]).to eq(disks_path(q: "web-old"))
      get disks_path(grow_volume: db_data.id, instance: "db-1")
      expect(response).to redirect_to(instance_path(db, tab: "disks", dialog: "grow", volume: db_data.id))
      get disks_path(grow_volume: db_data.id, show: "unattached") # whatever the list is narrowed to
      expect(response).to redirect_to(instance_path(db, tab: "disks", dialog: "grow", volume: db_data.id))
      get disks_path(grow_volume: 0)
      expect(dialog).to be_nil
    end

    it "writes the instance's file with the volume grown, the change naming its file" do
      grow(db_data, "200")
      change = ChangeRequest.order(:id).last
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(kind: "volume_grow", volume_path: data["path"], title: "Grow volume data on db-1 to 200 GB in fleet (Legacy)", grown_to: 200, attached_volume?: true)
      expect(change.files).to eq([ { "write" => values.merge("volumes" => [ data.merge("size_gb" => 200), logs ]) } ])
      expect(flash[:notice]).to start_with("Growing data.")
      get disks_path
      expect(page.at_css("#volume_#{db_data.id} .c-disk").text).to include("Growing")
      expect(page.at_css("#volume_#{db_data.id} .c-size").text.squish).to eq("100 → 200 GB")
    end

    # Reserved: db-1's 60 GB and its 110 GB of volumes, and the 53 GB kept (QA-VOLUME-CAPACITY, FR-2.1).
    it "is refused past the host's disk total, asks past 80% of it, and counts only what it adds" do
      kept.update!(recorded_gb: 60) # a grow that failed: the larger counts, so 233 GB
      HostCapacity.current.update!(disk_gb: 300)
      grow(kept, "128")
      expect(response).to have_http_status(:unprocessable_content)
      expect(dialog.at_css("#volume_change_problems").text.squish).to eq("Adds 68 GB disk. Disk would need 301 GB: 233 reserved + 68 requested, over the host's 300 GB by 1 GB.")
      expect(dialog.at_css("#volume_change_request_accept_warning")).to be_nil
      grow(kept, "127")
      expect(dialog.at_css("#volume_change_problems")).to be_nil
      expect(dialog.at_css("#volume_change_request_size_gb")["value"]).to eq("127")
      expect(dialog.at_css("#volume_change_request_accept_warning_error").text).to eq("Disk would reach 300 of 300 GB (100%).")
      expect(dialog.text).to include("Grow anyway, past 80% of the host")
      expect(ChangeRequest.where(kind: "volume_grow")).to be_empty
      expect { post grow_volume_path(kept), params: { volume_change_request: { size_gb: "127", accept_warning: "1" } } }.to change(ChangeRequest.where(kind: "volume_grow"), :count).by(1)
      grow(db_data, "160") # an attached one's old address: on to its tab, with why
      expect(flash[:alert]).to eq("Nothing was done. Disk would reach 293 of 300 GB (98%).")
    end

    it "is refused while the host has no totals, as Resize is; Detach and Delete aren't" do
      HostCapacity.delete_all
      db.update!(power_state: "on")
      grow(kept, "80")
      expect(dialog.at_css("#volume_change_problems").text).to include("Requests are refused until the host's totals are set in Settings → Sizes and capacity.")
      expect(VolumeChangeRequest.new(action: "detach", volume_id: db_data.id)).to be_valid
      expect(VolumeChangeRequest.new(action: "delete", volume_id: kept.id)).to be_valid
    end

    it "grows an unattached volume in its volumes file" do
      grow(kept, "80")
      change = ChangeRequest.order(:id).last
      expect(change).to have_attributes(kind: "volume_grow", title: "Grow volume data (unattached, from web-old) to 80 GB in fleet (Legacy)", attached_volume?: false, target_path: "tf-config/projects/fleet/volumes_web-old.tf")
      expect(change.files).to eq([ { "volumes" => { "name" => "web-old", "volumes" => [ kept.file_values.merge("size_gb" => 80), kept_logs.file_values ] } } ])
    end

    it "takes only more than both vSphere's size and state's, and refuses a size it doesn't know" do
      kept.update!(real_gb: 40, recorded_gb: 60) # a grow that failed on the lock left state ahead
      { "60" => "More than 60 GB: a disk can grow, never shrink", "50" => "More than 60 GB: a disk can grow, never shrink", "" => "Use a whole number of GB",
        "70000" => "Use a whole number of GB up to 65,536" }.each do |size, words|
        grow(kept, size, q: "data")
        expect(response).to have_http_status(:unprocessable_content), size
        expect(dialog.at_css("#volume_change_request_size_gb_error").text).to eq(words), size
        expect(dialog.css("input[type=hidden]").to_h { [ _1["name"], _1["value"] ] }).to include("q" => "data")
      end
      kept.update!(real_gb: nil)
      grow(kept, "300")
      expect(dialog.at_css("#volume_change_request_size_gb_error").text).to eq("Its real size isn't known yet: refresh, then grow it")
      expect(ChangeRequest.where(kind: "volume_grow")).to be_empty
    end

    it "goes on at the tab when an attached volume's is refused, with the size typed and why" do
      grow(db_data, "80")
      expect(response).to redirect_to(instance_path(db, tab: "disks", dialog: "grow", volume: db_data.id, size_gb: 80))
      expect(flash[:alert]).to eq("Nothing was done. More than 100 GB: a disk can grow, never shrink.")
      follow_redirect!
      expect(page.at_css("dialog#disk_dialog input#volume_change_request_size_gb")["value"]).to eq("80")
    end

    it "refuses the console's own instance, an instance with a change waiting, and a volume its file doesn't declare" do
      allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(console_vm: { tenant: "legacy/fleet", name: "db-1" }))
      expect(VolumeChangeRequest.new(action: "grow", volume_id: db_data.id).refusal).to eq("db-1 runs the console: growing its volume would power it off mid-apply.")
      # A Delete doesn't power it off: it is refused for being attached only.
      expect(VolumeChangeRequest.new(action: "delete", volume_id: db_data.id).refusal).to start_with("Can't delete yet")
      allow(Rails.configuration.x).to receive(:console).and_call_original
      open = ChangeRequest.propose!(root: "legacy/fleet", title: "Resize", kind: "resize", actor: operator, files: [ { "write" => values.merge("num_cpus" => 4, "volumes" => [ data, logs ]) } ])
      grow(db_data, "200")
      expect(flash[:alert]).to include("already has a change waiting (##{open.id})")
      open.update!(state: "rejected")
      extra = volume!("extra", path: "volumes/db-1/extra.vmdk", instance: "db-1")
      expect(VolumeChangeRequest.new(action: "grow", volume_id: extra.id).refusal).to eq("db-1's file on main doesn't declare extra: refresh, then grow it.")
      db.update!(removed_at: Time.current)
      expect(VolumeChangeRequest.new(action: "grow", volume_id: db_data.id).refusal).to eq("Its instance, db-1, isn't current: refresh, then grow it.")
      expect(VolumeChangeRequest.new(action: "grow", volume_id: 0).refusal).to eq("That volume is gone.")
    end

    it "refuses an unattached volume whose file isn't known or is changing, or whose root a move holds" do
      kept.update!(volumes_file: nil)
      expect(VolumeChangeRequest.new(action: "grow", volume_id: kept.id).refusal).to eq("Its volumes file isn't on main yet: refresh, then grow it.")
      kept.update!(volumes_file: "web-old")
      open = ChangeRequest.propose!(root: "legacy/fleet", title: "Delete logs", kind: "volume_delete", actor: operator, volume_path: kept_logs.path,
                                    files: [ { "volumes" => { "name" => "web-old", "volumes" => [ kept.file_values ] } } ])
      expect(VolumeChangeRequest.new(action: "grow", volume_id: kept.id).refusal).to eq("Change ##{open.id} changes its volumes file: finish it first.")
      open.update!(state: "rejected")
      allow(ChangeRequest).to receive(:hold_refusal).and_return("A move holds fleet (Legacy).")
      expect(VolumeChangeRequest.new(action: "grow", volume_id: kept.id).refusal).to eq("A move holds fleet (Legacy).")
    end

    it "turns the database's refusal of a second pending change into the form's error" do
      form = VolumeChangeRequest.new(action: "grow", volume_id: db_data.id, size_gb: 200)
      allow(ChangeRequest).to receive(:propose!).and_raise(ActiveRecord::RecordNotUnique)
      expect(form.submit!(actor: operator)).to be_nil
      expect(form.errors[:base]).to eq([ "Another change of data's file was opened just now: open it from Activity, or try again." ])
      expect(VolumeChangeRequest.new(action: "grow").conflict_message).to include("this volume")
    end
  end

  # A volume that a retired instance left in a tenant whose deletion began: it goes, or the deletion never ends.
  describe "in a tenant being deleted" do
    let!(:shop) { overview_tenant!("shop") }
    let!(:left) { Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.web-old_stats", path: "volumes/web-old/stats.vmdk", name: "stats", volumes_file: "web-old", observed_at: Time.current, declared_gb: 20, recorded_gb: 20, real_gb: 20) }

    before { shop.update!(state: "deleting") }

    it "can only be deleted: its row has Delete and no other action" do
      get disks_path
      expect(page.css("#delete_volume_#{left.id}").sole["class"]).to eq("bs")
      expect(page.css("#attach_#{left.id}, #grow_volume_#{left.id}")).to be_empty
      expect(page.css("#attach_#{kept.id}, #grow_volume_#{kept.id}, #delete_volume_#{kept.id}").size).to eq(3)

      secret
      delete(left)
      change = ChangeRequest.order(:id).last
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(kind: "volume_delete", root: "shop", volume_path: left.path)
      expect(change.file_operations).to eq([ [ :delete, "tf-config/tenants/shop/volumes_web-old.tf" ] ])
      expect(Run.last).to have_attributes(job_type: "propose", root: "shop")
    end

    it "is read again by Refresh until the volume is gone" do
      post refresh_instances_path
      expect(Run.where(job_type: "plan").pluck(:root)).to include("shop", "legacy/fleet")
      Run.delete_all
      left.update!(removed_at: Time.current)
      post refresh_instances_path
      expect(Run.where(job_type: "plan").pluck(:root)).not_to include("shop")
    end

    it "is what the tenant's page asks for first, then Continue deleting" do
      get tenant_page_path_for_settings
      expect(page.at_css("#delete").text.squish).to include("Volume stats from web-old is left in tenant shop: delete it on Disks first.")
      expect(page.at_css("#delete form")).to be_nil
      left.update!(removed_at: Time.current)
      get tenant_page_path_for_settings
      expect(page.at_css("#delete form")["action"]).to eq(delete_tenant_path("shop"))
    end

    def tenant_page_path_for_settings = tenant_path("shop", tab: "settings")

    it "keeps the others of its file" do
      logs = Volume.create!(left.attributes.except("id").merge("address" => "vsphere_virtual_disk.web-old_logs", "path" => "volumes/web-old/logs.vmdk", "name" => "logs"))
      secret
      delete(left)
      operation, file = ChangeRequest.order(:id).last.file_operations.sole
      expect([ operation, file.path, file.volumes ]).to eq([ :write, "tf-config/tenants/shop/volumes_web-old.tf", [ logs.file_values ] ])
    end

    it "refuses every other change of it" do
      grow(left, 40)
      expect(response).to have_http_status(:unprocessable_content)
      expect(dialog.text).to include("Tenant shop is being deleted: its volumes can only be deleted.")
      make = ->(kind, files) { ChangeRequest.propose!(root: "shop", kind:, title: "x", actor: operator, files:, volume_path: left.path) }
      expect { make.("volume_grow", [ { "volumes" => { "name" => "web-old", "volumes" => [ left.file_values ] } } ]) }.to raise_error(ActiveRecord::RecordInvalid, /Root is not included/)
      # An attached one's is a change of its instance's file, which takes a tenant that stays.
      expect { make.("volume_delete", [ { "write" => values.merge("volumes" => []) } ]) }.to raise_error(ActiveRecord::RecordInvalid, /aren't generated files/)
    end

    it "is refused while the change that takes the tenant's root is open" do
      last = ChangeRequest.create!(root: "network", kind: "tenant", title: "x", state: "waiting_for_approval", files: shop.deletion_files("remove"), **ChangeRequest.requested_by(operator))
      shop.update!(delete_change_request: last)
      secret
      delete(left)
      expect(response).to have_http_status(:unprocessable_content)
      expect(dialog.text).to include("Change ##{last.id} deletes tenant shop: finish it first.")
      last.update!(state: "rejected")
      expect(VolumeChangeRequest.new(action: "delete", volume_id: left.id).refusal).to be_nil
    end
  end

  it "says in the dialog what only the change's own checks refuse" do
    kept.update_columns(tenant: "elsewhere")
    secret
    delete(kept)
    expect(response).to have_http_status(:unprocessable_content)
    expect(dialog.at_css("#volume_change_refused").text).to eq("Nothing was changed: Validation failed: Root is not included in the list.")
    expect(ChangeRequest.where(kind: "volume_delete")).to be_empty
  end

  describe "Delete" do
    it "opens over the list with the name to type, and asks for a new code even within the 8 hours" do
      secret
      get disks_path(delete_volume: kept_logs.id)
      expect(dialog.at_css("h2").text).to eq("Delete logs?")
      expect(dialog.text).to include("This deletes logs and everything on it, volumes/web-old/logs.vmdk. It can't be undone.", "Type logs to confirm")
      expect(dialog.at_css("form")["action"]).to eq(delete_volume_path(kept_logs))
      SecondFactors.step_up(operator_session: OperatorSession.sole, code: totp_code(secret), purpose: "approve")
      get disks_path(delete_volume: kept_logs.id, q: "logs")
      expect_second_factor_form(dialog.at_css("form"), "delete volume logs from web-old", fill: { "confirm_name" => "logs" })
      expect(page.at_css("main form a")["href"]).to eq(disks_path(delete_volume: kept_logs.id, q: "logs"))
      get disks_path(grow_volume: kept_logs.id)
      expect(dialog.at_css("form")["data-second-factor"]).to be_nil # a request like any other
    end

    it "takes the name typed and a new code, then writes its volumes file without the volume" do
      secret
      delete(kept_logs, name: "nope")
      expect(response).to have_http_status(:unprocessable_content)
      expect(dialog.text).to include("Nothing was done: type logs exactly to confirm.")
      delete(kept_logs, code: "000000")
      expect(response).to have_http_status(:forbidden)
      expect(page.at_css("main").text).to include("That code didn't match.")
      expect(ChangeRequest.where(kind: "volume_delete")).to be_empty
      delete(kept_logs)
      change = ChangeRequest.order(:id).last
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(kind: "volume_delete", volume_path: kept_logs.path, attached_volume?: false, volume_in_use: nil)
      get disks_path
      expect(page.at_css("#volume_#{kept_logs.id} .c-disk .pill.bad").text).to eq("Deleting")
    end

    it "says it was deleted already when asked again from an old page, before the next refresh or after it" do
      secret
      delete(kept_logs)
      change = ChangeRequest.order(:id).last
      run = Run.create!(job_type: "apply", parameters: { "root" => kept_logs.tenant, "change_request" => change.id }, root: kept_logs.tenant, state: "succeeded",
                        started_at: 1.minute.from_now, finished_at: 2.minutes.from_now, **Run.starter_columns(operator))
      change.update!(state: "applied", apply_run: run)
      again = lambda do
        delete(kept_logs, name: "", code: "")
        expect(response).to redirect_to(disks_path)
        expect(flash[:notice]).to eq("logs was deleted already.")
      end
      again.()
      kept_logs.update!(removed_at: 3.minutes.from_now)
      again.()
      expect(ChangeRequest.where(kind: "volume_delete").count).to eq(1)
      kept_logs.update!(removed_at: nil, observed_at: 1.hour.from_now) # one made since at the same path
      delete(kept_logs, name: "nope")
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "says so of a volume only when its own Delete was applied: same path, same tenant" do
      name = -> { VolumeChangeRequest.deleted_name(kept_logs.id) }
      run = Run.create!(job_type: "apply", parameters: { "root" => kept_logs.tenant }, root: kept_logs.tenant, state: "succeeded", started_at: 1.minute.from_now, finished_at: 2.minutes.from_now, **Run.starter_columns(operator))
      done = ChangeRequest.create!(root: kept_logs.tenant, title: "Delete volume logs", kind: "volume_delete", volume_path: kept_logs.path, state: "applied", apply_run: run,
                                   files: [ { "volumes" => { "name" => "web-old", "volumes" => [ kept.file_values ] } } ], **ChangeRequest.requested_by(operator))
      expect(name.()).to eq("logs")
      { state: "rejected", kind: "volume_grow", volume_path: kept.path, root: "legacy/other" }.each do |column, other|
        was = done[column]
        done.update_columns(column => other)
        expect(name.()).to be_nil, column.to_s
        done.update_columns(column => was)
      end
      expect(VolumeChangeRequest.deleted_name(0)).to be_nil
    end

    # Terraform would delete the file before it takes it off the instance (VOLUME-DELETE-ATTACHED).
    it "offers it for no attached volume, created from an image or not, and refuses it on the server" do
      secret
      [ values, values.except("image_ovf").merge("disk_label" => "Hard disk 1") ].each_with_index do |file, i|
        ChangeRequest.where(target_path: db.instance_file).update_all(files: [ { "write" => file.merge("volumes" => [ data, logs ]) } ])
        get disks_path
        expect(page.at_css("#delete_volume_#{db_logs.id}")).to be_nil
        expect(page.at_css("#delete_volume_#{kept.id}")).to be_present # attached to nothing
        delete(db_logs, code: totp_code(secret, offset: i))
        expect(response).to have_http_status(:unprocessable_content)
        expect(dialog.at_css("#volume_change_refused").text).to eq("Can't delete yet: volume logs is attached to db-1.")
      end
      expect(ChangeRequest.where(kind: "volume_delete")).to be_empty
    end

    it "checks again under the lock: a volume attached since is refused" do
      form = VolumeChangeRequest.new(action: "delete", volume_id: kept.id)
      expect(form).to be_valid
      kept.update!(instance_name: "db-1", path: "volumes/db-1/logs.vmdk")
      allow(form).to receive(:valid?).and_wrap_original do |valid|
        allow(form).to receive(:valid?).and_call_original
        valid.call || true
      end
      expect(form.submit!(actor: operator)).to be_nil
      expect(form.errors[:base]).to eq([ "Can't delete yet: volume data is attached to db-1." ])
    end

    it "deletes an unattached volume from its volumes file, and the file with its last" do
      secret
      delete(kept)
      change = ChangeRequest.order(:id).last
      expect(change.files).to eq([ { "volumes" => { "name" => "web-old", "volumes" => [ kept_logs.file_values ] } } ])
      change.update!(state: "rejected")
      kept_logs.update!(removed_at: Time.current)
      delete(kept, code: totp_code(secret, offset: 1))
      expect(ChangeRequest.order(:id).last.file_operations.sole).to eq([ :delete, "tf-config/projects/fleet/volumes_web-old.tf" ])
    end

    it "says a service uses it, when one's input on main names a path on the volume" do
      InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", services: { "postgres" => { "data_dir" => "/srv/data/postgresql/17" }, "docker" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
      refusal = -> { VolumeChangeRequest.new(action: "delete", volume_id: db_data.id).refusal }
      # No catalog recorded yet: a placement can't be read, so it fails closed (review of #354).
      expect(refusal.()).to eq("The console hasn't recorded main's service catalog, so it can't tell which services use /srv/data: refresh, then try again")
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
      expect(refusal.()).to eq("postgres's data_dir is on /srv/data: it can't be deleted while a service uses it")
    end

    it "is refused while a services change of its instance is open, and again at approval when a service's input came onto it since" do
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
      services = ChangeRequest.new(root: "legacy/fleet", title: "Services", state: "waiting_for_approval", kind: "services", target_path: Generated::ServicesFile.path_for("legacy/fleet", "db-1"),
                                   files: [ { "services" => { "name" => "db-1", "services" => {} } } ], **ChangeRequest.requested_by(operator))
      services.save!(validate: false) # its catalog isn't this spec's
      get disks_path(delete_volume: db_data.id)
      expect(dialog.at_css("#volume_change_refused").text).to include("Change ##{services.id} changes db-1's services: finish it first.")
      services.update_columns(state: "rejected")
      # One opened before it was refused.
      change = ChangeRequest.create!(root: "legacy/fleet", title: "Delete volume data on db-1", kind: "volume_delete", volume_path: data["path"], state: "waiting_for_approval", plan_hash: "p" * 64,
                                     head_sha: "b" * 40, base_sha: "a" * 40, files: [ { "write" => values.merge("volumes" => [ logs ]) } ], **ChangeRequest.requested_by(operator))
      in_use = InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", services: { "docker" => { "data_root" => "/srv/data/docker" } }, commit_sha: "a" * 40, synced_at: Time.current)
      post approve_change_request_path(change), params: { plan_hash: "p" * 64, power_off: "1", second_factor_code: totp_code(secret) }
      expect(flash[:alert]).to eq("Nothing was approved: docker's data_root is on /srv/data: it can't be deleted while a service uses it. Reject this change.")
      expect(change.reload.state).to eq("waiting_for_approval")
      in_use.destroy!
      # An open services change of db-1 that places Docker's data root on it, opened since: refused too (review of #354).
      services.update_columns(state: "waiting_for_approval", files: [ { "services" => { "name" => "db-1", "services" => { "docker" => { "data_root_volume" => "data" } } } } ])
      expect(change.volume_in_use).to eq("Docker data root is on /srv/data: it can't be deleted while a service uses it. Reject this change.")
      services.update_columns(state: "rejected")
      # Nothing on it: still attached.
      expect(change.volume_in_use).to eq("Can't delete yet: volume data is attached to db-1. Reject this change.")
      expect(change.approve!(actor: operator, plan_hash: "p" * 64)).to be(false)
      change.update_columns(merge_sha: "c" * 40, merged_at: Time.current, pr_number: 42)
      expect(change.volume_in_use).to eq("Can't delete yet: volume data is attached to db-1. Main no longer declares volume data: revert pull request #42 on GitHub, then refresh and reject this change.")
    end
  end
end
