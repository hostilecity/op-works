require "rails_helper"

# Detach on an instance's Disks tab, on Disks and on its change's page (VOLUME-DELETE-ATTACHED; owner, 2026-12-23; mockups
# disks-detach-*.html, instance-disks-*.html, change-detach-*.html). What its runs do is detach_jobs_spec.rb's.
#
# RUN_DUMPS=<folder> saves each page as it renders, for the pull request's screenshots.
RSpec.describe "Detach a volume", :signed_in, type: :request do
  let(:base) do
    { "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "network" => "tenant",
      "image_ovf" => "/rails/storage/images/debian13-2026-w47.ova" }
  end
  let(:data) { { "name" => "data", "size_gb" => 100, "unit" => 1, "path" => "volumes/db-1/data.vmdk" } }
  let(:logs) { { "name" => "logs", "size_gb" => 10, "unit" => 2, "path" => "volumes/db-1/logs.vmdk" } }
  let(:db_values) { base.merge("name" => "db-1", "disk_uuid" => true, "volumes" => [ data, logs ]) }
  let!(:shop) { new_tenant!("shop", posture: "public", root_written: true, interface_identifier: "opt8") }
  let!(:db) { instance!("db-1", db_values, disk_count: 3) }
  let!(:db_data) { volume!("data", data["path"], instance: "db-1", gb: 100) }
  let!(:db_logs) { volume!("logs", logs["path"], instance: "db-1", gb: 10) }

  before do
    freeze_time # one check measures every disk at once
    infrastructure_app!("hostilecity/op-works", actor: operator)
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant: "shop", name: "db-1", state: "generated", services: { "docker" => {}, "postgres" => { "data_volume" => "data" } }, commit_sha: "a" * 40, synced_at: Time.current)
    { "/" => [ 18, 40 ], "/srv/data" => [ 71, 100 ], "/srv/logs" => [ 0.3, 10 ] }.each do |at, (used, of)|
      SizeSample.create!(tenant: "shop", name: "db-1", kind: "filesystem", subject: at, bytes: (used * 1.gigabyte).to_i, capacity: of.gigabytes, taken_at: Time.current)
    end
  end

  def instance!(name, values, **attributes)
    ChangeRequest.create!(root: "shop", title: "Request #{name}", state: "applied", files: [ { "write" => values } ], merge_sha: "c" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator))
    Instance.create!(tenant: "shop", name:, address: "module.#{name}", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on", guest_id: "debian11_64Guest",
                     os: "Debian 13", dns_name: "#{name}-vm.example.net", network: "tenant", observed_at: Time.current, **attributes)
  end

  def volume!(name, path, instance: nil, file: nil, gb: 50)
    Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.#{path.split('/')[1]}_#{name}", path:, name:, instance_name: instance, attached_to: instance, volumes_file: file,
                   observed_at: Time.current, declared_gb: gb, recorded_gb: gb, real_gb: gb)
  end

  def held!(held) = allow(Integrations::RemoveDisk).to(receive(:held).and_return(held))

  def page = Nokogiri::HTML(response.body)

  def text(css) = page.at_css(css)&.text&.squish

  def tab(**params) = get(instance_path(db, tab: "disks", **params))

  def acts(volume) = page.css("#volume_#{volume.id} .disk-card-act > *").map { _1.text.squish }

  def detach(volume = db_logs) = post(detach_volume_instance_path(db, volume_id: volume.id))

  def dump(name)
    return unless ENV["RUN_DUMPS"]

    FileUtils.mkdir_p(ENV["RUN_DUMPS"])
    File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)
  end

  describe "on the Disks tab" do
    it "is beside Grow, or a short reason is in its place" do
      tab
      dump("tab")
      expect([ acts(db_data), acts(db_logs) ]).to eq([ [ "Grow", "In use: can't detach" ], %w[Grow Detach] ])
      expect(page.at_css("#detach_volume_#{db_logs.id}")["aria-label"]).to eq("Detach logs")
      expect(page.at_css("#system_disk .disk-card-act").text.squish).to eq("Grow")
      db.update!(power_state: "off")
      tab
      dump("tab-off")
      expect([ acts(db_data), acts(db_logs) ]).to eq([ [ "Grow", "Start db-1 first" ] ] * 2)
      db.update!(power_state: "on")
      allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(console_vm: { tenant: "shop", name: "db-1" }))
      tab
      dump("tab-console")
      expect([ acts(db_data), acts(db_logs) ]).to eq([ [ "Runs the console" ] ] * 2) # once, for both
    end

    it "opens over the tab, says what is kept, and asks for no name or code" do
      tab(dialog: "detach", volume: db_logs.id)
      dump("dialog")
      dialog = page.at_css("dialog#disk_dialog")
      expect(dialog.text.squish).to eq("Detach logs from db-1? Everything on it is kept, and db-1 keeps running. It can't use /srv/logs any more. You can attach it again, or delete it. Needs approval Cancel Detach logs")
      expect([ dialog.css("input").map { _1["name"] } - [ "authenticity_token" ], dialog["data-drawer-opener-value"] ]).to eq([ [], "detach_volume_#{db_logs.id}" ])
      tab(dialog: "detach", volume: db_data.id)
      expect(page.at_css("dialog#disk_dialog")).to be_nil
    end

    it "opens a change that takes it out of the instance's file and keeps it in its volumes file" do
      volume!("old", "volumes/db-1/old.vmdk", file: "db-1", gb: 5)
      detach
      change = ChangeRequest.order(:id).last
      expect(response).to redirect_to(change_request_path(change))
      expect(flash[:notice]).to eq("Detaching logs from db-1. It needs your approval once it is ready.")
      expect(change).to have_attributes(kind: "volume_detach", volume_path: logs["path"], instance_name: "db-1", title: "Detach volume logs from db-1 in shop", detach_step: nil)
      expect(change.files).to eq([ { "write" => db_values.merge("volumes" => [ data ]) },
                                   { "volumes" => { "name" => "db-1", "volumes" => [ { "name" => "old", "size_gb" => 5, "path" => "volumes/db-1/old.vmdk" }, { "name" => "logs", "size_gb" => 10, "path" => logs["path"] } ] } } ])
      expect(change.paths).to eq(%w[instance_db-1 volumes_db-1].map { "tf-config/tenants/shop/#{_1}.tf" })
      tab
      dump("tab-detaching")
      expect(text("#volume_#{db_logs.id}_state")).to eq("Detaching… getting ready Details")
      expect(acts(db_logs)).to be_empty
      change.update_columns(state: "waiting_for_approval")
      tab
      expect(text("#volume_#{db_logs.id}_state")).to eq("Detaching it is ready for your approval Review")
    end

    it "is refused on the server too: in use, off, on the console's own instance, or beside an open services change" do
      refused = lambda do |volume, words|
        detach(volume)
        expect(response).to have_http_status(:unprocessable_content)
        expect(text("#disk_problems")).to eq(words)
      end
      refused.(db_data, "PostgreSQL data directory is on /srv/data: it can't be detached while a service uses it")
      db.update!(power_state: "off")
      refused.(db_logs, "Start db-1 first: a volume is unmounted there before it's detached.")
      db.update!(power_state: "on")
      services = ChangeRequest.create!(root: "shop", title: "Services", kind: "services", files: [ { "services" => { "name" => "db-1", "services" => { "docker" => {} } } } ], **ChangeRequest.requested_by(operator))
      refused.(db_logs, "Change ##{services.id} changes db-1's services: finish it first.")
      tab
      expect(acts(db_logs)).to eq([ "Grow", "Finish the open change first" ])
      services.update!(state: "rejected")
      allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(console_vm: { tenant: "shop", name: "db-1" }))
      refused.(db_logs, "db-1 runs the console: a volume can't be detached from it.")
      db_logs.update!(instance_name: nil, volumes_file: "db-1")
      expect(VolumeChangeRequest.new(action: "detach", volume_id: db_logs.id).refusal).to eq("It isn't attached to an instance.")
      expect(ChangeRequest.where(kind: "volume_detach")).to be_empty
    end

    it "says what to add when the last ESXi host test found that the console may not take disks off" do
      held!("no")
      tab(dialog: "detach", volume: db_logs.id)
      dump("dialog-permission")
      dialog = page.at_css("dialog#disk_dialog")
      expect(dialog.text.squish).to eq("Can't detach logs yet The console isn't allowed to take disks off instances yet. Give its ESXi user Virtual machine › Change Configuration › Remove disk. " \
                                       "It covers every instance on the host. Then test ESXi host in Settings. Close")
      expect(dialog.at_css("button[type=submit]")).to be_nil
      detach
      expect(response).to have_http_status(:unprocessable_content)
      held!("unknown") # the host's answer to the request is the last word
      detach
      expect(response).to redirect_to(change_request_path(ChangeRequest.order(:id).last))
    end
  end

  # As its runs leave it.
  def change!(state, step: nil, unmounted: nil, facts: {}, **columns)
    ChangeRequest.create!(root: "shop", title: "Detach volume logs from db-1 in shop", kind: "volume_detach", volume_path: logs["path"], pr_number: 431, branch: "console/change-81", head_sha: "b" * 40, base_sha: "a" * 40,
                          files: [ { "write" => db_values.merge("volumes" => [ data ]) }, { "volumes" => { "name" => "db-1", "volumes" => [ logs.except("unit") ] } } ],
                          state: "proposing", detach_step: step, detach_facts: { "vm" => "vm-1", "unit" => 2, "unmounted" => unmounted }.merge(facts).compact, **ChangeRequest.requested_by(operator)).tap do |change|
      run = Run.create!(job_type: "propose", state: "succeeded", root: "shop", parameters: { "root" => "shop", "change_request" => change.id }, summary: "Plan: 0 to add, 1 to change, 0 to destroy.", started_at: 6.minutes.ago, finished_at: 5.minutes.ago, **Run.starter_columns(operator))
      summary = { "rows" => [ { "label" => "Volume logs, 10 GB", "was" => "On db-1", "value" => "Unattached" } ], "also" => [], "complete" => true, "nothing" => false, "destroys" => false, "power_off" => [], "log" => false, "plan_hash" => "f" * 64,
                  "effects" => [ { "level" => "warn", "text" => "db-1 can't use /srv/logs any more" }, { "level" => "note", "text" => "Everything on the volume is kept" }, { "level" => "note", "text" => "db-1 keeps running" } ] }
      change.update_columns(plan_run_id: run.id, plan_hash: "f" * 64, plan_summary: summary, state:, **columns)
      next if %w[waiting_for_approval rejected].include?(state) && columns[:approved_at].nil?

      apply = Run.create!(job_type: "apply", state: state == "applied" ? "succeeded" : "failed", failure_reason: ("error" unless state == "applied"), root: "shop", parameters: { "root" => "shop", "change_request" => change.id }, started_at: 4.minutes.ago,
                          finished_at: 1.minute.ago, **Run.starter_columns(operator))
      change.update_columns(apply_run_id: apply.id, approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40, approved_at: 4.minutes.ago, approved_by_label: "jane@example.com", touched_at: columns.fetch(:touched_at, 2.minutes.ago))
    end
  end

  def steps!(change, **steps)
    steps.each_with_index do |(name, (state, *lines)), i|
      lines.each { |line| RunLog.new(change.apply_run).console(line) }
      last = change.apply_run.log_lines.maximum(:position)
      ChangeStep.create!(change_request: change, apply_run: change.apply_run, run: change.apply_run, name: name.to_s, state:, started_at: (4 - i).minutes.ago, finished_at: ((3 - i).minutes.ago + 9.seconds unless state == "running"),
                         first_line: last - lines.size + 1, last_line: last)
    end
  end

  def show(change, name)
    get change_request_path(change)
    expect(response).to have_http_status(:ok)
    dump(name)
  end

  def card = page.css("#change_notice p").map { _1.text.squish }

  def ways = page.css("#change_notice .chg-line > *").map { _1.text.squish }

  CHECKS = [ "CI passed on pull request #431.", "db-1 has volumes/db-1/logs.vmdk once, at unit 2, with no snapshot." ].freeze

  describe "its change's page" do
    it "says what changes while it waits, with the disk under Technical details" do
      show(change!("waiting_for_approval"), "waiting")
      expect(text("h1")).to eq("Detach volume logs from db-1")
      expect(text("#change_story .chg-diff")).to eq("Volume logs, 10 GB On db-1 → becomes Unattached")
      expect(page.css(".chg-effects li").map { _1.text.squish }).to eq([ "db-1 can't use /srv/logs any more", "Everything on the volume is kept", "db-1 keeps running", "Nothing else changes" ])
      expect(page.at_css("[aria-labelledby=detach_heading]").text.squish).to eq("Detach Disk[datastore1] volumes/db-1/logs.vmdk Fromdb-1, SCSI unit 2 FileKept")
      expect(page.css(".chg-act button").map(&:text)).to include("Approve", "Reject")
    end

    it "says it is done, and that its file was gone when it was" do
      change = change!("applied", step: "detached", merge_sha: "8" * 40, merged_at: 2.minutes.ago)
      steps!(change, final_checks: [ "done", *CHECKS ], unmount_volume: [ "done", "Unmounted logs on db-1. It isn't mounted anywhere on db-1 any more.", "Merged pull request #431 as 8888888." ],
                     detach_volume: [ "done", "Took volumes/db-1/logs.vmdk off db-1. Its file is kept." ])
      show(change, "done")
      expect([ text("h1"), text("#change_status") ]).to eq([ "Detached volume logs from db-1", "Done" ])
      expect(page.css("#change_steps summary, #change_steps .st-name").map { _1.text.squish }.join(" ")).to include("Final checks", "Unmount logs", "Detach logs")
      change.update!(detach_facts: change.detach_facts.merge("file_gone" => true))
      show(change, "done-file-gone")
      expect(card).to eq([ "logs is off db-1, but its file is gone. Delete it on Disks." ])
    end

    it "has Try again and Reject at a stop before the merge" do
      change = change!("failed", facts: { "holder" => "the container app-web" }, failure: "The container app-web still uses it.")
      steps!(change, final_checks: [ "done", *CHECKS ], unmount_volume: [ "running", "opw-volume-unmount: /srv/logs was unmounted, but it is still mounted for the container app-web", "Mounted logs on db-1 again. Nothing was merged or taken off." ])
      show(change, "stopped")
      expect([ text("h1"), card, ways ]).to eq([ "Couldn't unmount logs", [ "logs is still attached to db-1.", "The container app-web still uses it." ], [ "Try again", "Reject", "Stop app-web first." ] ])
      expect(page.at_css("#change_notice form[data-turbo-confirm]")["data-turbo-confirm"]).to eq("Reject this change? logs stays attached to db-1. Its pull request is closed.")
      tab
      dump("tab-stopped")
      expect(text("#volume_#{db_logs.id}_state")).to eq("The detach stopped. logs is still attached to db-1. Details")
      expect(acts(db_logs)).to eq([ "Grow" ])
    end

    it "says what is known of the mount at the other stops before it" do
      show(change!("failed", touched_at: nil, failure: "Remove db-1's snapshot in ESXi, then try again"), "stopped-checks")
      expect(card).to eq([ "Nothing was done.", "Remove db-1's snapshot in ESXi, then try again" ])
      ChangeRequest.where(kind: "volume_detach").update_all(state: "rejected")
      show(change!("failed", step: "unmounted", unmounted: true, facts: { "mount_failed" => true }, failure: "Something still uses it"), "stopped-not-mounted")
      expect(card.first).to eq("logs is still attached to db-1, but not mounted.")
      ChangeRequest.where(kind: "volume_detach").update_all(state: "rejected")
      show(change!("failed", step: "unmounting", unmounted: true, failure: "Interrupted: the worker stopped while this run was running."), "stopped-interrupted")
      expect(card.first).to eq("logs may not be mounted on db-1.")
      tab
      expect(acts(db_data)).to eq([ "Finish the detach first" ]) # its volume may be unmounted: nothing else of its volumes starts
      expect(VolumeRequest.new(action: "add", instance_id: db.id, name: "new", size_gb: 1).blocked.short).to eq("[Finish the detach under way] first")
    end

    it "can only be finished after the merge" do
      { "unfinished" => [ { step: "unmounted", unmounted: true, failure: "vSphere said: Another task is already in progress" }, "logs is unmounted, but still on db-1. Everything on it is safe." ],
        "unfinished-not-known" => [ { step: "detaching", unmounted: true, failure: "Interrupted: the worker stopped while this run was running." }, "logs may still be on db-1." ],
        "unfinished-permission" => [ { failure: "The console's ESXi user needs the permission to remove disks: add it, then try again" }, "logs is still attached to db-1." ],
        "unfinished-not-mounted" => [ { step: "unmounted", unmounted: true, facts: { "mount_failed" => true }, failure: "The console's ESXi user needs the permission to remove disks: add it, then try again" }, "logs is still attached to db-1, but not mounted." ] }
        .each do |name, (at, now)|
        ChangeRequest.where(kind: "volume_detach").update_all(state: "rejected")
        change = change!("failed", merge_sha: "8" * 40, merged_at: 2.minutes.ago, **at)
        steps!(change, final_checks: [ "done", *CHECKS ], unmount_volume: [ "done", "Merged pull request #431 as 8888888." ], detach_volume: [ "running", "Failed: #{at[:failure]}" ])
        show(change, name)
        expect([ text("h1"), card, ways ]).to eq([ "Couldn't detach logs", [ now, at[:failure] ], [ "Try again", "Other changes in shop wait until this is done." ] ])
      end
    end

    it "asks again for a VM made again, with no Reject" do
      show(change!("waiting_for_approval", merge_sha: "8" * 40, merged_at: 2.minutes.ago, failure: "db-1 was made again outside the console. logs is at SCSI unit 4 there."), "made-again")
      expect(text("#detach_started")).to eq("It has started, so it can only be finished.")
      expect(page.css(".chg-act button").map(&:text)).to eq([ "Approve" ])
      expect(card.first).to eq("db-1 was made again outside the console. logs is at SCSI unit 4 there.")
    end

    it "says what a rejected one left, and that one is being rejected" do
      change = change!("rejected", facts: { "mount_run" => 0 }, touched_at: 1.minute.ago, approved_at: 1.minute.ago, ended_by_label: "jane@example.com")
      run = Run.create!(job_type: "volumes", state: "failed", failure_reason: "exit_status", root: "shop", parameters: { "tenant" => "shop", "instance" => "db-1" }, finished_at: Time.current, **Run.starter_columns(operator))
      show(change, "rejected-not-mounted")
      expect(page.at_css("main").text.squish).to include("Rejected by jane@example.com. logs is still attached to db-1, but not mounted. View its volumes run")
      run.update_columns(state: "succeeded", failure_reason: nil)
      show(change, "rejected")
      expect(page.at_css("main").text.squish).to include("Rejected by jane@example.com. logs is still attached to db-1.")
      waiting = change!("waiting_for_approval")
      post reject_change_request_path(waiting)
      expect(flash[:notice]).to eq("Rejecting: a worker run closes its pull request on GitHub first.")
      show(waiting, "rejecting")
      expect([ text("#change_status"), page.at_css("form#approve_change") ]).to eq([ "Rejecting", nil ])
    end
  end

  describe "on Disks" do
    it "stays its instance's, as Detaching, until it is done, whatever main says by then" do
      change = change!("failed", step: "unmounted", unmounted: true, merge_sha: "8" * 40, merged_at: 2.minutes.ago, failure: "x")
      db_logs.update!(instance_name: nil, volumes_file: "db-1") # as a refresh after the merge records it
      get disks_path
      dump("disks-detaching")
      row = page.at_css("#volume_#{db_logs.id}")
      expect([ row.at_css(".c-disk strong").text.squish, row.at_css(".c-inst a").text, row.css(".c-act a, .mr a").pluck("href") ]).to eq([ "logs Detaching", "db-1", [ change_request_path(change) ] ])
      tab
      dump("tab-unfinished")
      expect(text("#volume_#{db_logs.id}_state")).to include("Details")
      change.update_columns(state: "applied", detach_step: "detached")
      get disks_path
      dump("disks-unattached")
      row = page.at_css("#volume_#{db_logs.id}")
      expect([ row.at_css(".c-inst").text.squish, row.css(".c-act a, .mr a").map(&:text) ]).to eq([ "Not attached From db-1", %w[Attach Grow Delete] ])
      get disks_path(attach: db_logs.id)
      expect(page.at_css("dialog").text.squish).to include("logs, 10 GB, from db-1.")
      db.update!(removed_at: Time.current)
      get disks_path
      expect(page.at_css("#volume_#{db_logs.id} .c-inst").text.squish).to eq("Not attached From db-1, retired")
    end

    it "can be attached again to the instance it was on, and never ahead of another volume" do
      ChangeRequest.where(kind: "request").update_all(files: [ { "write" => db_values.merge("volumes" => [ logs ]) } ]) # data was detached
      db_data.update!(instance_name: nil, volumes_file: "db-1")
      db.update!(disk_count: 2)
      form = VolumeRequest.new(action: "attach", instance_id: db.id, volume_id: db_data.id)
      change = form.submit!(actor: operator)
      expect(form.errors.full_messages).to be_empty
      expect(change.files.first.dig("write", "volumes").map { [ _1["name"], _1["unit"] ] }).to eq([ [ "logs", 2 ], [ "data", 3 ] ])
      change.update!(state: "rejected")
      ChangeRequest.where(kind: "request").update_all(files: [ { "write" => db_values.merge("volumes" => [ logs.merge("unit" => 15) ]) } ])
      expect(VolumeRequest.new(action: "attach", instance_id: db.id, volume_id: db_data.id).blocked.short).to eq("No room for another volume")
      ChangeRequest.where(kind: "request").update_all(files: [ { "write" => db_values.except("image_ovf").merge("disk_label" => "Hard disk 1", "volumes" => [ logs ]) } ]) # imported: matched by label
      expect(VolumeRequest.new(action: "attach", instance_id: db.id, volume_id: db_data.id).submit!(actor: operator).files.first.dig("write", "volumes").last["unit"]).to eq(1)
    end
  end

  it "keeps a services change from opening, and a services run from starting, while it is under way" do
    change = change!("failed", step: "unmounted", unmounted: true, failure: "x")
    form = ServicesRequest.new(instance: db, services: { "docker" => {} })
    form.valid?
    expect(form.errors[:base]).to include("Finish detaching logs from db-1 first (change ##{change.id}).")
    run = Runs.start!(job_type: "services_restart", parameters: { tenant: "shop", instance: "db-1" }, actor: operator)
    Runs::ServicesRestartJob.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused")
    expect(run.log_lines.last.text).to eq("Failed: Finish detaching logs from db-1 first (change ##{change.id}): nothing was done")
  end
end
