require "rails_helper"

# A change's page (CHANGE-PAGE; mockups change-*.html): its summary beside the plan it was made from and no other, what
# it says when something isn't described, and every state of the spec's table.
RSpec.describe "A change's page", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:totp_secret) { enrol_second_factor(operator).first }
  let(:volume) { "volumes/db-1/data.vmdk" }
  let(:write) do
    { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian12_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "disk_uuid" => true,
      "volumes" => [ { "name" => "data", "size_gb" => 40, "unit" => 1, "path" => volume } ] }
  end
  let(:rules) { { "tenant" => "shop", "vms" => {}, "rules" => [], "egress" => [] } }
  let(:change) { change!("volume_grow", title: "Grow volume data on db-1 to 40 GB in fleet (Legacy)", volume_path: volume) }
  let(:grown) { plan_of(planned("vsphere_virtual_disk.db-1_data", "update", before: volume_file(volume, 20), after: volume_file(volume, 40)), held: { "module.db-1.vsphere_virtual_machine.this" => old_vm("db-1", volumes: [ volume ]) }) }

  before do
    infrastructure_app!("hostilecity/op-works", actor: operator)
    # Only what the page reads of a change's files is here: what each kind's files must be is ChangeRequest's specs'.
    %i[files_match_kind files_are_generated_files].each { |check| allow_any_instance_of(ChangeRequest).to receive(check) }
  end

  def change!(kind, title: "A change", files: [ { "write" => write } ], root: "legacy/fleet", state: "proposing", **rest)
    ChangeRequest.new(kind:, title:, files:, root:, state:, **rest, **ChangeRequest.requested_by(operator)).tap do |made|
      made.valid?
      made.target_path ||= "tf-config/projects/fleet/instance_db-1.tf"
      made.save!(validate: false)
    end
  end

  def run!(change, type = "propose", state: "succeeded", **) = Run.create!(job_type: type, state:, root: change.root, parameters: { "root" => change.root, "change_request" => change.id }, **Run.starter_columns(operator), **)

  # As the worker leaves it: the plan and the summary made of it, in one update.
  def waits!(change, plan, run: run!(change, summary: plan.summary), summary: Runs::ChangeSummary.for(change, plan))
    change.waiting_on!(plan_run: run, plan:, head_sha: "b" * 40, base_sha: "a" * 40, summary:)
    change
  end

  def approved!(change, **) = change.update!(approved_plan_hash: change.plan_hash, approved_head_sha: "b" * 40, approved_at: Time.utc(2026, 12, 21, 14, 8), approved_by_label: "jane@example.com", **)

  def page = Nokogiri::HTML(response.body)

  def show(change)
    get change_request_path(change)
    expect(response).to have_http_status(:ok)
    expect_lists_to_agree(change)
    expect_the_bell_to_agree(change)
    page
  end

  def text(selector) = page.at_css(selector)&.text&.squish

  def open? = page.at_css("#technical_details").key?("open")

  describe "the summary" do
    it "says the difference, the effects and that nothing else changes, with Technical details closed and Approve under it" do
      show(waits!(change, grown))
      expect(text("h1")).to eq("Grow volume data on db-1")
      expect(text("#change_status")).to eq("Needs you")
      expect(text(".chg-diff")).to eq("Volume data on db-1 20 GB → becomes 40 GB")
      expect(page.css(".chg-effects li").map { _1.text.squish }).to eq([ "db-1 restarts", "Nothing else changes" ])
      expect(text("label.ck")).to eq("db-1 can be powered off for this")
      expect(page.at_css("input[name=plan_hash]")["value"]).to eq(change.plan_hash)
      expect(open?).to be(false)
      expect(page.css("main h1").size).to eq(1)
      reject = page.at_css("#approve_change button[form=reject_change]") # one row, its own form, and no script needed
      expect(reject.text).to eq("Reject")
      expect(page.at_css("form#reject_change")["action"]).to eq(reject_change_request_path(change))
    end

    it "says Also changes for a setting of its own instance, apart from what is outside this request" do
      both = plan_of(planned("module.db-1.vsphere_virtual_machine.this", "update", before: old_vm("db-1"), after: old_vm("db-1").merge("cpu_hot_add_enabled" => true)),
                     planned("module.cache-1.vsphere_virtual_machine.this", "update", before: old_vm("cache-1"), after: old_vm("cache-1", memory: 8192)))
      show(waits!(change!("resize", title: "Resize db-1"), both))
      expect([ text("#also_own h2"), text("#also_changes h2") ]).to eq([ "Also changes", "Also changes, from outside this request" ])
      expect(text("#also_own li")).to include("module.db-1.vsphere_virtual_machine.this", "cpu_hot_add_enabled none → true")
      expect(page.css("#also_changes li").size).to eq(1)
    end

    it "gives Terraform's words for outputs, and says when their start is further back" do
      stub_const("RunsController::LOG_TAIL", 6)
      waits!(change, grown)
      lines = [ "Terraform will perform the following actions:", "  # vsphere_virtual_disk.db-1_data will be updated in-place", "  ~ size = 20 -> 40", "Plan: 0 to add, 1 to change, 0 to destroy.", "", "Changes to Outputs:", "  ~ db-1-ipv4 = (known after apply)", "", "Saved the plan" ]
      lines.each.with_index(1) { |line, i| RunLogLine.create!(run: change.plan_run, position: i, stream: "out", text: line) }
      show(change)
      expect(text("#plan_cut")).to eq("Its start isn't here. It's in the full log.")
      expect(page.css(".chg-log span").map { _1.text.strip }.compact_blank).to eq([ lines[3], lines[5], lines[6].strip ])
      stub_const("RunsController::LOG_TAIL", 9)
      show(change)
      expect(page.at_css("#plan_cut")).to be_nil
      expect(page.css(".chg-log span").size).to eq(7)
    end

    it "shows what isn't described in full, without the last line, naming every instance the approval lets restart" do
      other = plan_of(planned("module.db-1.vsphere_virtual_machine.this", "update", before: old_vm("db-1"), after: old_vm("db-1", cpus: 4)),
                      planned("module.cache-1.vsphere_virtual_machine.this", "update", before: old_vm("cache-1"), after: old_vm("cache-1", memory: 8192)),
                      planned("module.x.password_thing.this", "update", before: { "token" => "old" }, after: { "token" => "s3cret-value" }, sensitive: { "token" => true }),
                      planned("module.x.odd_thing.this", "create", after: {}))
      show(waits!(change!("resize", title: "Resize db-1"), other))
      expect(text("#also_changes h2")).to eq("Also changes, from outside this request")
      expect(page.css("#also_changes li").map { _1.text.squish }).to eq([ "module.cache-1.vsphere_virtual_machine.this updated in place: memory 4096 → 8192", "module.x.password_thing.this updated in place: token: a hidden value",
                                                                          "module.x.odd_thing.this created" ])
      expect(page.at_css("#nothing_else")).to be_nil
      expect(text("label.ck")).to eq("db-1 and cache-1 can be powered off for this")
      expect(response.body).not_to include("s3cret-value")
      expect(ChangeRequest.last.plan_summary.to_json).not_to include("s3cret-value")
    end

    it "opens Technical details for any delete, one that nothing else is wrong with, and makes Approve red for a loss" do
      gone = plan_of(planned("vsphere_virtual_disk.db-1_data", "delete", before: volume_file(volume, 10)))
      delete = waits!(change!("volume_delete", volume_path: volume, files: [ { "volumes" => { "name" => "db-1", "volumes" => [] } } ]), gone)
      show(delete)
      expect(open?).to be(true)
      expect(text(".gone")).to eq("Deleted")
      expect(page.at_css("#approve_change button")["class"]).to eq("btn-danger")
      delete.update!(state: "proposing")
      show(delete)
      expect(open?).to be(false) # its next plan isn't made yet
      rule = plan_of(planned('module.access_tenant_shop.opnsense_firewall_filter.targets["t1"]', "delete", before: firewall_rule))
      show(waits!(change!("access", root: "network", title: "Remove lab's rule in shop", files: [ { "tenant_access" => { "tenant" => "shop", "state" => rules } } ]), rule))
      expect(open?).to be(true)
    end

    it "never shows an older plan's summary beside a newer one, nor another plan's" do
      waits!(change, grown)
      smaller = plan_of(planned("vsphere_virtual_disk.db-1_data", "update", before: volume_file(volume, 20), after: volume_file(volume, 30)))
      expect(smaller.fingerprint).not_to eq(grown.fingerprint)
      waits!(change, smaller) # a second plan of the same change
      show(change)
      expect(text(".chg-diff .big")).to include("30 GB")
      expect(response.body).not_to include("40 GB</span>")

      waits!(change, grown, summary: nil) # the newest plan's summary couldn't be made: none, not the last one's
      expect(change.plan_summary).to be_nil
      show(change)
      expect(page.at_css(".chg-diff")).to be_nil

      waits!(change, grown)
      change.update_columns(plan_hash: smaller.fingerprint) # however it came apart, the two must match
      expect(change.plan_facts).to be_nil
      show(change)
      expect(page.at_css(".chg-diff, #nothing_else")).to be_nil
      change.update_columns(plan_hash: nil, plan_summary: nil)
      expect(change.plan_facts).to be_nil
    end

    it "shows a change from before summaries by its title and the plan's counts, with Technical details open" do
      waits!(change, grown, summary: nil)
      show(change)
      expect(text("h1")).to eq("Grow volume data on db-1")
      expect(text("#no_summary")).to eq("0 to add, 1 to change, 0 to destroy.")
      expect(page.at_css("#nothing_else")).to be_nil
      expect(text("label.ck")).to eq("The instance can be powered off for this")
      expect(open?).to be(true)
      change.update_columns(plan_run_id: nil)
      show(change)
      expect(text("#no_summary")).to eq("The plan is in Technical details.")
    end

    it "says a services check that didn't finish needs its log read, and never that nothing else changes" do
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
      services = change!("services", title: "Install Docker on db-1 in fleet (Legacy)", files: [ { "services" => { "name" => "db-1", "services" => { "docker" => {} } } } ])
      facts = Runs::ChangeSummary::ServiceRules::Facts.new(before: {}, after: { "docker" => {} }, catalog: StoredCatalog.catalog, recaps: [ nil ])
      waits!(services, Runs::ServicesPlan.for("x", "y", "Ansible's check didn't finish"), summary: Runs::ChangeSummary.for(services, nil, services: facts))
      show(services)
      expect(text("h1")).to eq("Install Docker on db-1")
      expect(text("#change_story")).to include("Installs Docker", "The check didn't finish. Read the log before approving.")
      expect(page.at_css("#change_story a")["href"]).to eq(run_path(services.plan_run))
      expect(page.at_css("#nothing_else")).to be_nil
    end

    it "says what stopped the console getting into an instance, where to fix it, and that nothing was changed" do
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
      files = [ { "services" => { "name" => "db-1", "services" => { "docker" => {} } } } ]
      key = Runs::Reach.words(:sign_in, "db-1")
      stopped = change!("services", files:, target_path: "tf-config/projects/fleet/instance_db-1.services.yml", state: "failed", merge_sha: "c" * 40, pr_number: 7, failure: key)
      show(stopped)
      expect([ text("#change_notice .now"), text("#change_notice .why") ]).to eq([ "Nothing was changed on db-1.", key ])
      expect(page.css("#change_notice a").to_h { [ _1.text, _1["href"] ] }).to include("Instance access" => edit_integration_path("vm_access"), "How to set it up" => Runs::Reach::GUIDE)
      expect(text("#change_notice")).to include("Try again")
      stopped.update!(failure: Runs::Reach.words(:reach, "db-1"), touched_at: Time.current)
      show(stopped)
      expect(text("#change_notice .now")).to eq("It failed partway, so db-1 may be partly changed.")
      expect(text("#change_notice")).not_to include("How to set it up")

      # One that waits on such a check from before it was refused.
      stopped.update!(state: "rejected")
      waiting = change!("services", files:, target_path: stopped.target_path, pr_number: 8)
      checked = run!(waiting, "service_propose")
      RunLog.new(checked).console("$ ansible-playbook playbook.yml --limit db-1.example.net --check")
      RunLog.new(checked.reload).out("fatal: [db-1.example.net]: UNREACHABLE! => {\"msg\": \"Permission denied (publickey).\"}")
      waits!(waiting, Runs::ServicesPlan.for("x", "y", "Ansible's check didn't finish"), run: checked, summary: nil)
      show(waiting)
      expect(text("#change_notice .now")).to eq(key)
      expect(text("#change_notice")).to include("Try again", "How to set it up")
      expect(page.at_css("#approve_change")).to be_nil
      post approve_change_request_path(waiting), params: { plan_hash: waiting.plan_hash }
      expect(flash[:alert]).to eq("Nothing was approved: #{key}")
      expect(waiting.reload.state).to eq("waiting_for_approval")
      post plan_again_change_request_path(waiting)
      expect(waiting.reload).to have_attributes(state: "proposing", replan_head_sha: "b" * 40)
      expect(flash[:notice]).to eq("Checking it again. It needs your approval once it is ready.")
    end

    it "says what an empty plan means for each kind that has one, and lists many rows" do
      new_tenant!("ci", posture: "protected", interface_identifier: "opt9", root_written: true)
      empty = Runs::CombinedPlan.new("ci" => plan_of, "legacy/fleet" => plan_of)
      move = change!("move", root: "ci", source_root: "legacy/fleet", state: "applied")
      { "tidy" => "Nothing changes. db-1 can't be resized or retired until this is done.", "revert" => "Nothing changes: db-1 stays in fleet (Legacy)" }.each do |kind, words|
        show(waits!(change!(kind, root: "ci", source_root: "legacy/fleet", move_change_request: move), empty))
        expect(text("#nothing_else")).to eq(words)
        ChangeRequest.where(kind:).update_all(state: "rejected") # one open change of a file at a time
      end
      show(waits!(change!("tenant", root: "network", files: [ { "tenant_root" => { "tenant" => "ci", "file" => "backend.tf", "bucket" => "tf-state-example" } } ]), plan_of))
      expect(text("h1")).to eq("Prepare ci for instances")
      expect(text("#nothing_else")).to eq("Nothing else changes")
      show(waits!(change!("resize"), plan_of))
      expect(text("#nothing_else")).to eq("Nothing changes")
      ChangeRequest.where(kind: "resize").update_all(state: "rejected")
      request = plan_of(planned("module.db-1.vsphere_virtual_machine.this", "create", after: new_vm("db-1"), unknown: ChangePlans::NEW_VM_LATER))
      facts = Runs::ChangeSummary.for(change!("request"), request)
      facts["rows"] << { "label" => "Image", "was" => "a", "value" => "b", "gone" => true, "lines" => [ "one", "two" ] }
      show(waits!(ChangeRequest.last, request, summary: facts))
      expect(page.css(".chg-rows > div").map { _1.text.squish }).to eq([ "New instance db-1 2 vCPU, 4 GB memory, 40 GB system disk, on the private network", "System /rails/storage/images/debian13-1.0.0.ova", "Image a →becomes b onetwo" ])
    end
  end

  describe "Technical details" do
    it "holds the plan's own text, coloured by what it does, the files, the pull request, the commits and every run" do
      waits!(change, grown)
      change.update!(pr_number: 412)
      lines = [ "Refreshing state...", "Terraform will perform the following actions:", "  # vsphere_virtual_disk.db-1_data will be updated in-place", "  ~ resource \"vsphere_virtual_disk\" \"db-1_data\" {",
                "  - old", "  + new", "Plan: 0 to add, 1 to change, 0 to destroy.", "Saved the plan" ]
      lines.each.with_index(1) { |line, i| RunLogLine.create!(run: change.plan_run, position: i, stream: "out", text: line) }
      show(change)
      expect(page.css(".chg-log span").map { [ _1["class"], _1.text.strip ] }).to eq([ [ nil, lines[1] ], [ nil, lines[2].strip ], [ "mod", lines[3].strip ], [ "del", "- old" ], [ "add", "+ new" ], [ nil, lines[6] ] ])
      expect(text("#technical_details")).to include("tf-config/projects/fleet/instance_db-1.tf generated", "#412 on GitHub ↗ (opens in a new tab)", "Planned commitbbbbbbb, the pull request's head", "On top ofaaaaaaa on main",
                                                    "Foldertf-config/projects/fleet", "Propose ##{change.plan_run_id}Succeeded")
      change.update!(state: "applied", merge_sha: "c" * 40, merged_at: Time.utc(2026, 12, 21, 14, 11), base_sha: nil)
      show(change)
      expect(text("#technical_details")).to include("merged 21 Dec 14:11 UTC", "Planned commitbbbbbbb on main", "Merged asccccccc")
    end
  end

  describe "where it stands" do
    it "says what the worker is doing, then that it's done, by whom and when" do
      waits!(change, grown)
      apply = run!(change, "apply", state: "running")
      approved!(change, state: "applying", apply_run: apply, merge_sha: "c" * 40, merged_at: Time.current, volume_powered_off_at: Time.current)
      show(change)
      expect(text("h1")).to eq("Growing volume data on db-1")
      expect(text("#change_progress p")).to eq("db-1 was shut down for this, and is started again after it.")
      expect(page.at_css("#change_notice")).to be_nil
      expect(page.at_css(".chg-story.slim")).to be_present
      expect(page.css(".chg-diff .big").size).to eq(1)
      expect(page.at_css(".chg-effects, #nothing_else")).to be_nil # what approving would bring, not what happened
      expect(page.at_css(".nav-link[aria-current=page]").text.strip).to eq("Activity")
      change.update!(volume_powered_off_at: nil)
      show(change)
      expect(text("#change_progress p")).to eq("Working on it.")
      expect(text(".chg-meta")).to start_with("Approved by jane@example.com, 21 Dec 14:08 UTC · requested by #{operator.email} · tenant fleet")

      apply.update!(state: "succeeded", finished_at: Time.utc(2026, 12, 21, 14, 15))
      change.update!(state: "applied")
      show(change)
      expect([ text("h1"), text("#change_status") ]).to eq([ "Grew volume data on db-1", "Done" ])
      expect(text(".chg-meta")).to include("finished 21 Dec 14:15 UTC")

      change.update!(filesystem_ungrown_at: Time.current)
      show(change)
      expect([ text("h1"), text("#change_status") ]).to eq([ "Volume data grew, its filesystem didn't yet", "Waiting for db-1" ])
      expect(text(".chg-say")).to eq("db-1 is off. The filesystem grows once it's running.")

      change.update!(filesystem_ungrown_at: nil, volume_powered_off_at: 2.hours.ago)
      show(change)
      expect(text("#change_notice")).to include("isn't known to be on again.", "Turn it on in ESXi, or leave it off, then confirm.", "db-1's power is how I want it")
    end

    it "says an instance left off by its grow, with Try again first within the hour and its power's confirmation first after it" do
      failure = "db-1 is powered off: the volume was grown, but powering it on failed (The host has no free memory). Power it on in ESXi's host client now"
      change.update!(state: "failed", merge_sha: "c" * 40, failure:, volume_powered_off_at: 5.minutes.ago)
      show(change)
      expect(text("h1")).to eq("Couldn't start db-1")
      expect(text(".chg-meta")).to start_with("Grow volume data on db-1 · ")
      expect(text("#change_notice")).to include("The disk grew to 40 GB. db-1 is still off.", failure, "Starts db-1 first, then asks you to approve the rest.")
      expect(page.css("#change_notice button").map(&:text)).to eq([ "Try again", "db-1's power is how I want it" ])
      change.update!(volume_powered_off_at: 2.hours.ago)
      show(change)
      expect(text("h1")).to eq("db-1 may be off")
      expect(page.css("#change_notice button").map(&:text)).to eq([ "db-1's power is how I want it" ])
      change.update!(volume_powered_off_at: 5.minutes.ago, failure: "db-1 is powered off: the apply didn't finish (x), and powering it on failed (y). Power it on")
      show(change)
      expect(text("#change_notice .now")).to eq("db-1 is still off.")
      change.update!(failure: nil) # as Try again leaves it
      waits!(change, grown)
      show(change)
      expect(text("#change_notice .now")).to start_with("db-1 was shut down at ")
      expect(page.at_css("#approve_change")).to be_present
    end

    it "says a rebuild that removed the instance and stopped, and one that failed before it" do
      rebuild = change!("rebuild", files: [ { "write" => write.merge("rebuild" => "1", "image_ovf" => "/i/d.ova") } ], state: "failed", merge_sha: "c" * 40, failure: "db-1 is gone: the apply destroyed it and didn't create the new instance (x).")
      show(rebuild)
      expect(text("h1")).to eq("db-1 is gone")
      expect(text("#change_notice")).to include("Its volumes are kept. Try again creates the new one.", "Try again")
      rebuild.update!(failure: "terraform exited with status 1")
      show(rebuild)
      expect(text("h1")).to eq("Rebuild db-1 didn't finish")
    end

    it "says nothing was touched only when no apply is recorded as having touched anything, whatever its run said" do
      change.update!(state: "failed", merge_sha: "c" * 40, failure: "held")
      change.update!(apply_run: run!(change, "apply", state: "failed", failure_reason: "refused"))
      show(change)
      expect(text("#change_notice .now")).to eq("Nothing was touched.")
      change.touched! # a removal ran, and what followed was refused
      first = change.touched_at
      travel 1.hour # only the first time is kept
      change.reload.touched!
      expect(change.reload.touched_at).to be_within(1.second).of(first)
      travel_back
      show(change)
      expect(text("#change_notice .now")).to eq("It failed partway, so db-1 may be partly changed.")
    end

    # After a restore from a backup (OPS-CONSOLE-RECOVERY) a run that was queued then may have run since.
    it "doesn't say nothing was done of one whose run was lost, also once it was tried again" do
      said = "The console lost track of this change: it may be done already. Check main before you try again."
      change.update!(state: "failed", failure: "Not started: its job was lost while it waited.")
      lost = run!(change, "apply", state: "failed", failure_reason: "not_queued")
      show(change)
      expect(text("#change_notice .now")).to eq(said)
      change.update!(merge_sha: "c" * 40, apply_run: lost)
      show(change)
      expect(text("#change_notice .now")).to eq(said)
      run!(change, state: "failed", failure_reason: "refused")
      show(change)
      expect(text("#change_notice .now")).to eq(said)
      change.touched!
      show(change)
      expect(text("#change_notice .now")).to eq("It failed partway, so db-1 may be partly changed.")
      change.update_columns(touched_at: nil, merge_sha: nil)
      waits!(change, grown)
      show(change)
      expect(page.at_css("form#reject_change")["data-turbo-confirm"]).to eq("Reject this change? The rest isn't carried out. Anything done already stays done.")
    end

    it "never says a change from before that record was untouched, once an apply of it ran" do
      change.update_columns(state: "failed", merge_sha: "c" * 40, failure: "held", touch_recorded: false)
      show(change)
      expect(text("#change_notice .now")).to eq("Nothing was touched.") # none ever ran
      change.update!(apply_run: run!(change, "apply", state: "failed", failure_reason: "refused"))
      show(change)
      expect(text("#change_notice .now")).to eq("It failed partway, so db-1 may be partly changed.")
      waits!(change, grown)
      show(change)
      expect(page.at_css("form#reject_change")["data-turbo-confirm"]).to eq("Reject this change? The rest isn't carried out. Anything done already stays done.")
    end

    it "says what a rejection leaves as it is after a partial apply, and that nothing more was done by a later refusal" do
      waits!(change, grown)
      change.update!(failure: "Infra CI failed on pull request #7: nothing was merged.", merge_sha: "c" * 40)
      change.touched!
      show(change)
      expect(text("#change_notice .now")).to eq("Tests failed, so nothing more was done.")
      expect(page.at_css("form#reject_change")["data-turbo-confirm"]).to eq("Reject this change? The rest isn't carried out. What was done already stays done.")
      change.update!(state: "rejected", ended_by_label: "sam@example.com", failure: nil)
      show(change)
      expect(text(".chg-say")).to eq("Rejected by sam@example.com. It isn't carried out any further. What was done already stays done.")
      waits!(change, grown, run: run!(change, "apply", state: "failed", failure_reason: "needs_approval"))
      show(change)
      expect(text("#change_notice .now")).to eq("Something changed since you approved, so nothing more was done. Check it and approve again.")
    end

    it "says it checks before anything is touched only while nothing was" do
      waits!(change, grown)
      approved!(change, state: "applying", apply_run: run!(change, "apply", state: "running"))
      show(change)
      expect(text("#change_progress p")).to eq("Checking once more before anything is touched.")
      change.touched! # an attached volume's Delete disconnects it before the merge
      show(change)
      expect(text("#change_progress p")).to eq("Working on it.")
    end

    it "keeps why it can't be approved beside its instance's power" do
      waits!(change, grown)
      change.update!(volume_powered_off_at: 2.hours.ago)
      allow_any_instance_of(ChangeRequest).to receive(:volume_in_use).and_return("PostgreSQL's data is on data. Reject this change.")
      show(change)
      expect(text("#change_notice .now")).to eq("PostgreSQL's data is on data. Reject this change.")
      expect(text("#change_notice")).to include("db-1 was shut down at ", "isn't known to be on again.", "db-1's power is how I want it")
    end

    it "names what may be partly changed, by kind" do
      { "access" => [ "network", [ { "tenant_access" => { "tenant" => "shop", "state" => rules } } ], "the firewall" ], "tenant" => [ "network", [ { "tenants" => { "tenant" => "shop", "step" => "assign", "entries" => [] } } ], "shop" ] }.each do |kind, (root, files, words)|
        show(change!(kind, root:, files:, state: "failed", merge_sha: "c" * 40, failure: "x", touched_at: Time.current))
        expect(text("#change_notice .now")).to eq("It failed partway, so #{words} may be partly changed.")
        expect(text(".chg-meta")).to end_with("tenant shop")
      end
      delete = change!("volume_delete", volume_path: volume, files: [ { "write" => write.merge("volumes" => []) } ], state: "failed", merge_sha: "c" * 40, failure: "x", touched_at: Time.current)
      show(delete)
      expect(text("#change_notice .now")).to eq("It failed partway, so db-1 may be partly changed. Volume data is disconnected from db-1.")
      delete.update!(failure: "couldn't unmount data on db-1: 1 unreachable, 0 failed")
      show(delete)
      expect(text("#change_notice .now")).to end_with("Volume data may be disconnected from db-1.")
      delete.update!(merge_sha: nil, pr_number: 7, approved_at: Time.current) # it unmounts before the merge
      show(delete)
      expect(text("#change_notice .now")).to eq("Volume data may be disconnected from db-1, and nothing else was touched. Try again finds out where it stopped.")
      delete.update!(merge_sha: "c" * 40, failure: nil) # as Approve leaves it
      waits!(delete, plan_of(planned("vsphere_virtual_disk.db-1_data", "delete", before: volume_file(volume, 10))), run: run!(delete, "apply", state: "failed", failure_reason: "needs_approval"))
      show(delete) # an attached volume can't be deleted yet (VOLUME-DELETE-ATTACHED), so approving again isn't offered
      expect(text("#change_notice .now")).to eq("Can't delete yet: volume data is attached to db-1. Main no longer declares volume data: revert pull request #7 on GitHub.")
      allow_any_instance_of(ChangeRequest).to receive(:attached_delete).and_return(nil) # rubocop:disable RSpec/AnyInstance
      show(delete)
      expect(text("#change_notice .now")).to end_with("Check it and approve again. Volume data is disconnected from db-1 until this is approved.")
      delete.update!(touched_at: nil)
      show(delete)
      expect(text("#change_notice .now")).to eq("Something changed since you approved, so nothing was done. Check it and approve again.")
    end

    # Nothing of a merged Delete of an attached volume can be applied (VOLUME-DELETE-ATTACHED).
    it "offers Reject for a merged Delete once a plan since its merge finds the volume on main again" do
      delete = change!("volume_delete", volume_path: volume, files: [ { "write" => write.merge("volumes" => []) } ], state: "failed", merge_sha: "c" * 40, merged_at: 1.hour.ago, pr_number: 7, failure: "x")
      rejects = -> { show(delete).css("#change_notice form").select { _1["action"] == reject_change_request_path(delete) }.size }
      reading = ->(at) { Run.create!(job_type: "plan", state: "succeeded", root: "legacy/fleet", parameters: { "root" => "legacy/fleet" }, started_at: at, **Run.starter_columns(operator)) }
      expect(rejects.()).to eq(0)
      expect(text("#change_notice")).to include("Try again")
      found = Volume.create!(tenant: "legacy/fleet", address: "vsphere_virtual_disk.db-1_data", path: volume, name: "data", instance_name: "db-1", observed_at: Time.current, last_plan_run: reading.(2.hours.ago))
      expect(rejects.()).to eq(0) # that plan read main from before the merge
      found.update!(last_plan_run: reading.(1.minute.ago), instance_name: nil)
      expect(rejects.()).to eq(0) # in state, and not in db-1's file
      post reject_change_request_path(delete)
      expect(delete.reload.state).to eq("failed")
      found.update!(instance_name: "db-1")
      expect(rejects.()).to eq(0) # its file isn't in state: a Delete that got that far isn't undone
      found.update!(recorded_gb: 10)
      delete.update!(touched_at: Time.current)
      expect(rejects.()).to eq(0)
      expect(text("#change_notice .now")).to eq("It failed partway, so db-1 may be partly changed. Volume data is disconnected from db-1.")
      expect(text("#change_notice")).to include("Try again")
      expect(delete.put_back_words).to eq("Main no longer declares volume data: revert pull request #7 on GitHub.")
      post reject_change_request_path(delete)
      expect(delete.reload.state).to eq("failed")
      delete.update!(touched_at: nil)
      expect(rejects.()).to eq(1)
      expect(page.at_css("#change_notice form[action='#{reject_change_request_path(delete)}']")["data-turbo-confirm"]).to include("Volume data stays as it is.")
      expect(text("#change_notice .now")).to eq("Volume data is on db-1 on main again. Reject this change.")
      expect(text("#change_notice")).not_to include("Try again")
      post plan_again_change_request_path(delete)
      expect(delete.reload.state).to eq("failed")
      expect(flash[:notice]).to start_with("It can't be tried again now")
      post reject_change_request_path(delete)
      expect(flash[:notice]).to eq("Rejected.")
      show(delete)
      expect(page.text.squish).to include("It wasn't carried out.")
      expect(delete.reload).to have_attributes(state: "rejected", pending?: false)
      expect(Run.where(job_type: "pull_close")).to be_empty
    end

    it "says each refusal before the merge in a sentence, with its own words under it, and any other as it is" do
      waits!(change, grown)
      { "Infra CI failed on pull request #7: nothing was merged." => "Tests failed, so nothing was done.", "Infra CI was cancelled on pull request #7: nothing was merged." => "Tests were cancelled, so nothing was done.",
        "CI hasn't started on pull request #7 after 10 minutes: nothing was merged." => "Tests never started, so nothing was done.",
        "Infra CI hasn't finished on pull request #7 after 30 minutes: nothing was merged." => "Tests didn't finish in time, so nothing was done.",
        "CI on pull request #7 couldn't be read for 30 minutes (x): nothing was merged." => "Tests didn't finish in time, so nothing was done." }.each do |failure, words|
        change.update!(failure:)
        show(change)
        expect([ text("#change_notice .now"), text("#change_notice .why") ]).to eq([ words, failure ])
      end
      change.update!(failure: "main is held by move #3: nothing was merged")
      show(change)
      expect(text("#change_notice .now")).to eq("Main is held by move #3: nothing was merged")
      expect(page.at_css("#change_notice .why")).to be_nil
    end

    it "says a conflict, a rejection, one after its merge, and its tenant's deletion" do
      change.update!(state: "failed", failure: "pull request #7 conflicts with main, which changed since it was opened")
      show(change)
      expect(text("#change_notice .now")).to eq("Something else changed it first. Nothing was done. Make the change again.")
      change.update!(state: "rejected", ended_by_label: "sam@example.com", failure: nil)
      show(change)
      expect([ text("h1"), text("#change_status"), text(".chg-say") ]).to eq([ "Grow volume data on db-1", "Rejected", "Rejected by sam@example.com. Nothing was done." ])
      change.update_columns(ended_by_label: nil) # not recorded
      show(change)
      expect(text(".chg-say")).to eq("Rejected. Nothing was done.")
      change.update_columns(ended_by_label: "sam@example.com")
      change.update!(merge_sha: "c" * 40)
      show(change)
      expect(text(".chg-say")).to eq("Rejected by sam@example.com. The change stays saved but isn't carried out.")
      waits!(change, grown)
      show(change)
      expect(page.at_css("form#reject_change")["data-turbo-confirm"]).to eq("Reject this change? The change stays saved but isn't carried out.")

      tenant = new_tenant!("shop", posture: "protected")
      create = change!("tenant", root: "network", files: [ { "tenants" => { "tenant" => "shop", "step" => "create", "entries" => [] } } ], state: "superseded", merge_sha: "c" * 40, failure: "x")
      show(create)
      expect(text("#change_replaced")).to eq("Its tenant's deletion took its place. x")
      get run_path(run!(create))
      expect(text("#run_change")).to eq("Part of Create tenant shop Replaced")
      tenant.update!(delete_change_request: change)
      show(create)
      expect(page.at_css("#change_replaced a")["href"]).to eq(change_request_path(change))
      expect(text("#change_status")).to eq("Replaced")
    end

    it "says an allow list that is half saved, and a Check and approve that stopped partway" do
      list = change!("access_list", files: [ { "access_list" => { "name" => "office", "addresses" => [ "a@example.com" ], "roots" => [ "legacy/fleet" ] } } ], state: "failed", failure: "x", target_path: "access_list/office")
      list.update_columns(apply_run_id: run!(list, "apply", state: "failed", failure_reason: "error").id)
      show(list)
      expect([ text("h1"), text("#change_notice .now") ]).to eq([ "Allow list office is half saved", "Some hostnames may already use the new addresses. Other changes to them wait until this is finished." ])
      expect(page.css("form[action='#{reject_change_request_path(list)}']")).to be_empty
      AccessAllowList.create!(name: "office").save_addresses!([ "a@example.com" ], actor: operator, change: list)
      waits!(list, plan_of)
      show(list)
      expect(text("#access_list_change")).to eq("The same addresses")
      expect(text("#nothing_else")).to eq("Nothing else changes")
      expect(text("#no_files")).to eq("None: an allow list's addresses are kept in the console. There's nothing to merge.")
      waits!(list, plan_of, summary: nil)
      show(list)
      expect(page.at_css("#access_list_change")).to be_present
      list.update!(state: "applied")
      waits!(list, plan_of).update!(state: "applied")
      show(list)
      expect(text("#access_list_change")).to eq("Allow list office has 1 address.")

      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
      check = change!("services", files: [ { "services" => { "name" => "db-1", "services" => {}, "main" => true } } ], state: "failed", failure: "x")
      show(check)
      expect([ text("h1"), text("#change_status"), text("#change_notice .now") ]).to eq([ "Bring db-1's services up to date", "Not done", "Nothing was done." ])
      check.update_columns(apply_run_id: run!(check, "service_apply", state: "failed", failure_reason: "exit_status").id, touched_at: Time.current)
      show(check)
      expect(text("#change_notice .now")).to eq("It failed partway, so db-1 may be partly changed. Check and approve again from its Services tab.")
    end

    it "says a volume a service uses can't be deleted, with Reject alone" do
      delete = waits!(change!("volume_delete", volume_path: volume, files: [ { "write" => write.merge("volumes" => []) } ]), plan_of)
      allow_any_instance_of(ChangeRequest).to receive(:volume_in_use).and_return("PostgreSQL's data is on data. Reject this change.")
      show(delete)
      expect(text("#change_notice")).to start_with("PostgreSQL's data is on data. Reject this change.")
      expect(page.at_css("#approve_change")).to be_nil
      expect(page.css(".chg-act .chg-line button").map(&:text)).to eq([ "Reject" ])
    end

    it "says each step of a move as it goes, and one whose record was all it missed" do
      new_tenant!("ci", posture: "protected", interface_identifier: "opt9", root_written: true)
      move = change!("move", root: "ci", source_root: "legacy/fleet", state: "applying", merge_sha: "c" * 40, approved_plan_hash: "f" * 64)
      { nil => "Connecting db-1 to ci's network.", "forgotten" => "Moving its outbound rules.", "network_applied" => "Restarting db-1.", "restarted" => "Waiting for its new address.", "addressed" => "Updating its DNS name.",
        "dns" => "Moving its services, backups and history.", "done" => "Finishing." }.each do |step, words|
        move.update_columns(move_step: step)
        show(move)
        expect(text("#change_progress p")).to eq(words)
      end
      move.update_columns(state: "failed", move_step: "done")
      show(move)
      expect([ text("h1"), text("#change_notice .now") ]).to eq([ "Move db-1 to ci didn't finish", "Every step is done, but the console didn't record it." ])
    end
  end

  # TUNNEL-ORIGIN-CERT: once it is applied, whether or not a plan's summary is there.
  it "says which routes were held back, and why" do
    words = "shop.example.net was held back, so it has no route yet. web-1's certificate for shop.example.net has expired. Renew it, then use Check and approve on edge-1's Services tab."
    removal = change!("services", title: "Remove route app.example.net from edge-1's tunnel", files: [ { "services" => { "name" => "edge-1", "services" => {} } } ], state: "waiting_for_approval", plan_hash: "x")
    removal.held_back!("shop.example.net" => words)
    get change_request_path(removal)
    expect(Nokogiri::HTML(response.body).css("[data-held-back]")).to be_empty # it says so of what was done
    [ {}, { "plan_hash" => "x", "rows" => [], "effects" => [], "also" => [], "complete" => true } ].each do |facts|
      removal.update_columns(state: "applied", plan_summary: facts.merge("held_back" => { "shop.example.net" => words }))
      get change_request_path(removal)
      expect(Nokogiri::HTML(response.body).css("#change_story [data-held-back]").map { _1.text.squish }).to eq([ words ])
    end
  end
end
