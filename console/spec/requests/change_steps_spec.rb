require "rails_helper"

# A change's steps on its page (CHANGE-STEPS, FR-S.6; mockups change-running.html to change-move.html): what each kind
# lists, where each stands whatever became of its run, the runs that follow an apply, and each step's own log.
RSpec.describe "A change's steps", :signed_in, type: :request do
  let(:volume) { "volumes/db-1/data.vmdk" }
  let(:write) { { "name" => "db-1", "volumes" => [ { "name" => "data", "size_gb" => 40, "unit" => 1, "path" => volume } ] } }
  let(:grow) { applying!("volume_grow", volume_path: volume, needs_power_off: true) }

  before do
    infrastructure_app!("hostilecity/op-works", actor: operator)
    # What each kind's files must be is ChangeRequest's specs'.
    %i[files_match_kind files_are_generated_files].each { |check| allow_any_instance_of(ChangeRequest).to receive(check) }
    allow_any_instance_of(ChangeRequest).to receive(:paths).and_return([ "tf-config/projects/fleet/instance_db-1.tf" ])
  end

  def change!(kind, title: "A change", files: [ { "write" => write } ], root: "legacy/fleet", state: "proposing", **rest)
    ChangeRequest.new(kind:, title:, files:, root:, state:, **rest, **ChangeRequest.requested_by(operator)).tap do |made|
      made.valid?
      made.target_path = rest.fetch(:target_path) { made.target_path || "tf-config/projects/fleet/instance_db-1.tf" }
      made.save!(validate: false)
    end
  end

  def run!(change, type = "apply", state: "running", root: change.root, parameters: {}, started_at: 5.minutes.ago, **rest)
    Run.create!(job_type: type, state:, root:, started_at:, failure_reason: ("error" if state == "failed"), finished_at: (1.minute.ago if %w[succeeded failed cancelled].include?(state)),
                parameters: { "tenant" => root, "change_request" => change.id }.merge(parameters), **Run.starter_columns(Audit::SYSTEM), **rest)
  end

  def approved = { approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40, approved_at: 5.minutes.ago, approved_by_label: "jane@example.com" }

  def applying!(kind, run: "running", **)
    change!(kind, **).tap { |change| change.update_columns(state: "applying", apply_run_id: run!(change, state: run).id, **approved) }
  end

  def step!(change, name, state = "done", run: change.apply_run, attempt: change.apply_run, **)
    times = { started_at: 4.minutes.ago, finished_at: (3.minutes.ago if %w[done failed].include?(state)), first_line: 1, last_line: (1 if state == "done") } unless state == "follows"
    ChangeStep.create!(change_request: change, apply_run: attempt, run:, name:, state:, **times.to_h, **)
  end

  def ends!(change, state, run: state == "applied" ? "succeeded" : "failed", **)
    change.apply_run.update!(state: run, failure_reason: ("error" if run == "failed"), finished_at: 1.minute.ago)
    change.update_columns(state:, **)
  end

  def later!(kind, **) = applying!(kind, **).tap { ends!(_1, "applied") }

  def volumes!(change, state) = run!(change, "volumes", state:, parameters: { "change_request" => nil, "instance" => "db-1" })

  def page = Nokogiri::HTML(response.body)

  def show(change)
    get change_request_path(change)
    expect(response).to have_http_status(:ok)
    expect_lists_to_agree(change)
    expect_the_bell_to_agree(change)
    page
  end

  def text(selector) = page.at_css(selector)&.text&.squish

  # The list as it is read: "Done: Final checks".
  def listed(change)
    show(change)
    page.css("#change_steps li").map { _1.at_css(".nm").text.squish }
  end

  # The list of an apply not started yet, after Final checks. One change at a time is open for an instance's file.
  def planned(kind, **)
    change = applying!(kind, run: "queued", **)
    listed(change).map { _1.delete_prefix("Not started: ") }.drop(1).tap { change.update_columns(state: "rejected") }
  end

  describe "each kind's, before its apply starts" do
    it "are the spec's for an instance" do
      services = { "services" => { "name" => "web-1" } }
      expect(planned("request", files: [ { "write" => write }, services ])).to eq([ "Create db-1", "Install its services", "Check its volumes" ])
      expect(planned("resize")).to eq([ "Resize db-1" ])
      expect(planned("resize", title: "Grow the system disk")).to eq([ "Grow the system disk", "Grow the filesystem" ])
      expect(planned("retire")).to eq([ "Delete db-1", "Retire its host in Fleet Security" ])
      expect(planned("rebuild")).to eq([ "Shut down db-1", "Replace db-1", "Check its volumes" ])
      InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", services: { "docker" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
      expect(planned("rebuild").last).to eq("Install its services")
      expect(planned("move", source_root: "legacy/fleet", root: "shop"))
        .to eq([ "Connect db-1 to shop's network", "Release it from fleet (Legacy)", "Move its outbound rules", "Restart db-1", "Get its new address", "Update its DNS name",
                 "Move its services, backups and history", "Restart its containers" ])
      expect(planned("tidy", source_root: "legacy/fleet")).to eq([ "Finish tidying up" ])
      expect(planned("revert", source_root: "legacy/fleet")).to eq([ "Put its files back", "Release the hold" ])
    end

    it "are the spec's for a volume" do
      expect(planned("volume_add", title: "Add volume data (10 GB) to db-1")).to eq([ "Attach volume data", "Set it up" ])
      expect(planned("volume_attach")).to eq([ "Attach the volume", "Set it up" ])
      expect(planned("volume_grow", volume_path: volume, needs_power_off: true)).to eq([ "Shut down db-1", "Grow the disk", "Start db-1", "Grow the filesystem" ])
      expect(planned("volume_grow", volume_path: volume)).to eq([ "Grow the disk", "Grow the filesystem" ])
      unattached = [ { "volumes" => { "name" => "db-1", "volumes" => [] } } ]
      expect(planned("volume_grow", volume_path: volume, files: unattached)).to eq([ "Grow the disk" ])
      expect(planned("volume_delete", volume_path: volume)).to eq([ "Unmount volume data", "Delete the disk" ])
      expect(planned("volume_delete", volume_path: volume, files: unattached)).to eq([ "Delete the disk" ])
    end

    it "are the spec's for services" do
      files = ->(uninstall = nil, *more) { [ { "services" => { "name" => "db-1", "services" => {}, "uninstall" => uninstall }.compact }, *more ] }
      expect(planned("services", files: files.())).to eq([ "Update db-1's services" ])
      expect(planned("services", files: files.(nil, { "tunnel" => {} }))).to eq([ "Update the tunnel in Cloudflare", "Update db-1's services" ])
      expect(planned("services", files: files.([ ServiceCatalog::TUNNEL ], { "delete" => "x" }))).to eq([ "Stop the tunnel", "Delete it in Cloudflare", "Update db-1's services" ])
      expect(planned("services", files: files.([ ServiceCatalog::RUNNER ]))).to eq([ "Remove the runner", "Update db-1's services" ])
      expect(planned("services", files: files.([ ServiceCatalog::FLEET_AGENT ]))).to eq([ "Uninstall the agent", "Retire its host in Fleet Security", "Update db-1's services" ])
    end

    it "are the spec's for the network, Cloudflare Access and a tenant" do
      expect(planned("access", root: "network")).to eq([ "Update the firewall" ])
      allow_any_instance_of(ChangeRequest).to receive(:roots).and_return(%w[shop])
      expect(planned("access_control", root: "shop")).to eq([ "Update Cloudflare Access" ])
      allow_any_instance_of(ChangeRequest).to receive(:roots).and_return(%w[shop lab])
      expect(planned("access_list", root: "shop", files: [ { "access_list" => { "name" => "owners", "addresses" => [] } } ])).to eq([ "Update Cloudflare Access for shop", "Update Cloudflare Access for lab", "Save the list" ])
      tenant = ->(step) { planned("tenant", root: "network", files: [ { "tenants" => { "tenant" => "shop", "step" => step, "entries" => [] } } ]) }
      expect(tenant.("create")).to eq([ "Prepare shop", "Create its network on the host", "Create it on the firewall", "Assign its interface" ])
      expect(tenant.("assign")).to eq([ "Set up its addresses and rules" ])
      expect(tenant.("drop")).to eq([ "Remove its rules and addresses", "Unassign its interface" ])
      expect(tenant.("remove")).to eq([ "Delete its network on the firewall", "Delete it on the host" ])
      expect(planned("tenant", root: "network", files: [ { "tenant_root" => { "tenant" => "shop" } } ])).to eq([ "Prepare shop" ])
      expect(planned("tenant_root")).to eq([ "Delete the tenant" ])
    end
  end

  it "says which is in progress, with its time counted on, announced apart from the logs, and those to come" do
    step!(grow, "final_checks")
    step!(grow, "shut_down", "running")
    expect(listed(grow)).to eq([ "Done: Final checks", "In progress: Shut down db-1", "Not started: Grow the disk", "Not started: Start db-1", "Not started: Grow the filesystem" ])
    expect(text("#change_steps [role=status]")).to eq("Shut down db-1: in progress")
    expect(text("#change_status")).to eq("In progress")
    expect(page.at_css("#change_progress")).to be_nil # the steps say it
    expect(page.at_css("#step_shut_down .tm")["data-controller"]).to eq("elapsed")
    expect(page.at_css("#step_final_checks .tm")).to have_attributes(text: "1 min").and(satisfy { !_1.key?("data-controller") })
    expect(page.css("#change_steps details").map { _1.key?("open") }).to eq([ false, false ])
    expect(page.at_css("#step_grow_disk details")).to be_nil # nothing to read yet
  end

  it "never leaves a step in progress, or done, on a worker that stopped" do
    step!(grow, "final_checks")
    step!(grow, "shut_down", "running")
    %w[failed cancelled].each do |state|
      ends!(grow, "failed", run: state, failure: "the worker stopped", merge_sha: "c" * 40)
      expect(listed(grow).second).to eq("Failed: Shut down db-1")
    end
    expect(text("h1")).to eq("Couldn't shut down db-1")
    expect(text("#change_steps [role=status]")).to eq("Shut down db-1: failed")
    ends!(grow, "applied") # it finished, and only the record of it didn't
    expect(listed(grow).second).to eq("Done: Shut down db-1")
    expect(listed(grow)).not_to include(a_string_including("Start db-1")) # not claimed either way
  end

  it "reads an applied change's own last step as done, however its run ended, and never fails on a step it doesn't know" do
    services = applying!("services", files: [ { "services" => { "name" => "db-1", "services" => {} } } ])
    step!(services, "final_checks")
    step!(services, "update_services", "running")
    services.update_columns(state: "applied") # its run goes on to what follows
    expect(listed(services).last).to eq("Done: Update db-1's services")
    ends!(services, "applied", run: "failed")
    expect(listed(services).last).to eq("Done: Update db-1's services")
    expect([ text("#change_status"), page.at_css("#change_notice") ]).to eq([ "Done", nil ])
    services.steps.last.update!(state: "failed")
    show(services)
    expect(text("#change_notice .now")).to eq("This step didn't finish.")
  end

  it "says an instance couldn't be started only while its power record says it may be off" do
    %w[final_checks shut_down grow_disk].each { step!(grow, _1) }
    step!(grow, "start_instance", "running")
    ends!(grow, "failed", failure: "the worker stopped", merge_sha: "c" * 40, touched_at: Time.current)
    show(grow)
    expect(text("h1")).to eq("Grow volume data on db-1 didn't finish")
    grow.update_columns(volume_powered_off_at: 5.minutes.ago, failure: "db-1 is powered off: powering it on failed")
    show(grow)
    expect(text("h1")).to eq("Couldn't start db-1")
    grow.steps.last.update!(state: "done") # a disk vSphere has at its old size
    grow.steps.third.update!(state: "failed")
    grow.update_columns(volume_powered_off_at: nil, failure: "the apply finished, but vSphere has it at 20 GB")
    show(grow)
    expect(text("h1")).to eq("Couldn't grow the disk")
  end

  it "says a change rejected while it waited was stopped, not failed" do
    step!(grow, "final_checks", "running")
    ends!(grow, "rejected", run: "cancelled")
    grow.apply_run.update!(failure_reason: "rejected")
    show(grow)
    expect(text("#earlier_attempts li")).to eq("Apply ##{grow.apply_run_id} Final checks: stopped")
  end

  it "lists the apply's own refresh plan in Technical details, not another of the root" do
    plans = [ 4.minutes.ago, 2.minutes.ago, 90.seconds.ago ].map { |at| run!(grow, "plan", state: "succeeded", created_at: at, parameters: { "change_request" => nil }) }
    step!(grow, "final_checks")
    step!(grow, "grow_disk")
    ends!(grow, "applied")
    show(grow)
    expect(page.css("#technical_details .runs a").map(&:text).grep(/Plan/)).to eq([ "Plan ##{plans.second.id}, refresh" ])
  end

  it "keeps today's headline for a failed final check, and shows the failed step and the one done after it otherwise" do
    step!(grow, "final_checks", "running")
    ends!(grow, "failed", failure: "x", touched_at: Time.current, merge_sha: "c" * 40)
    show(grow)
    expect(text("h1")).to eq("Grow volume data on db-1 didn't finish")
    grow.steps.first.update!(state: "done")
    step!(grow, "shut_down")
    step!(grow, "grow_disk", "failed")
    step!(grow, "start_instance")
    expect(listed(grow)).to eq([ "Done: Final checks", "Done: Shut down db-1", "Failed: Grow the disk", "Done: Start db-1", "Not started: Grow the filesystem" ])
    expect(text("h1")).to eq("Couldn't grow the disk")
    expect(page.at_css("#change_notice a[href^='/runs/']")).to be_nil # the step has its log
  end

  it "shows no steps for a change from before they were recorded, waiting, or being checked again" do
    ends!(grow, "applied")
    expect(listed(grow)).to be_empty
    expect(text("#change_status")).to eq("Done")
    step!(grow, "final_checks")
    grow.update_columns(state: "waiting_for_approval")
    expect(listed(grow)).to be_empty
    expect(text("#earlier_attempts li")).to eq("Apply ##{grow.apply_run_id} Final checks: done")
    ends!(grow, "failed", failure: "no", merge_sha: "c" * 40)
    run!(grow, "propose", state: "failed") # Try again's own check failed
    expect(listed(grow)).to be_empty
  end

  it "shows the latest attempt, and the earlier ones in Technical details" do
    step!(grow, "final_checks")
    step!(grow, "shut_down", "running")
    first = grow.apply_run
    first.update!(state: "failed", failure_reason: "interrupted", finished_at: 1.minute.ago)
    grow.update_columns(apply_run_id: run!(grow).id)
    step!(grow.reload, "final_checks", "running")
    expect(listed(grow).first(2)).to eq([ "In progress: Final checks", "Not started: Shut down db-1" ])
    expect(text("#earlier_attempts li")).to eq("Apply ##{first.id} Final checks: done · Shut down db-1: failed")
  end

  describe "the runs that follow an apply" do
    let(:follow) { volumes!(grow, "queued") }

    before do
      %w[final_checks shut_down grow_disk start_instance].each { step!(grow, _1) }
      step!(grow, "grow_filesystem", "follows", run: follow)
      Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true)
      ends!(grow, "applied")
    end

    it "keep the change in progress until they are finished, on the page only" do
      expect(listed(grow).last).to eq("Waiting: Grow the filesystem")
      expect([ text("h1"), text("#change_status") ]).to eq([ "Growing volume data on db-1", "In progress" ])
      expect(text(".chg-meta")).not_to include("finished")
      follow.update!(state: "running")
      expect(listed(grow).last).to eq("In progress: Grow the filesystem")
      follow.update!(state: "succeeded", finished_at: Time.utc(2026, 12, 21, 14, 15))
      expect(listed(grow).last).to eq("Done: Grow the filesystem")
      expect([ text("h1"), text("#change_status") ]).to eq([ "Grew volume data on db-1", "Done" ])
      expect(text(".chg-meta")).to include("finished")
      expect(page.css("#technical_details .runs a").map(&:text)).to include("Volumes ##{follow.id}")
      expect(grow.reload.state).to eq("applied")
    end

    it "say what failed, with today's retry, and are done once a later one succeeded" do
      RunLogLine.create!(run: follow, position: 1, stream: "console", text: "Failed: db-1's volumes aren't all mounted.")
      follow.update!(state: "failed", failure_reason: "exit_status")
      show(grow)
      expect([ text("h1"), text("#change_status") ]).to eq([ "Couldn't grow the filesystem", "Needs attention" ])
      expect(text("#change_notice")).to eq("The disk grew to 40 GB, but its filesystem didn't. db-1's volumes aren't all mounted. Try again It never formats a disk that has data.")
      expect(page.at_css("#follow_up form")["action"]).to eq(mount_volumes_path(Instance.last))
      again = volumes!(grow, "running")
      show(grow)
      expect(text("#change_status")).to eq("In progress")
      again.update!(state: "succeeded")
      volumes!(grow, "failed") # a later one's failure isn't this change's
      show(grow)
      expect(text("#change_status")).to eq("Done")
    end

    it "say one couldn't be started, once the apply that starts it has ended, until one is" do
      grow.steps.last.update!(run: nil)
      follow.destroy!
      grow.apply_run.update!(state: "running", finished_at: nil)
      expect(listed(grow).last).to eq("Waiting: Grow the filesystem")
      expect([ text("#change_status"), page.at_css("#change_notice") ]).to eq([ "In progress", nil ])
      ends!(grow, "applied")
      expect(listed(grow).last).to eq("Not started: Grow the filesystem")
      expect(text("#change_status")).to eq("Needs attention")
      expect(text("#change_notice .why")).to eq("The worker couldn't start it.")
      volumes!(grow, "succeeded")
      expect(listed(grow).last).to eq("Done: Grow the filesystem")
    end
  end

  # A volumes run that was going before the apply finished may have read main without this change (review of #396).
  it "isn't done by a run that was going already: it says so, and asks for Try again" do
    %w[final_checks shut_down grow_disk start_instance].each { step!(grow, _1) }
    volumes!(grow, "succeeded").update!(created_at: 10.minutes.ago, started_at: 10.minutes.ago)
    step!(grow, "grow_filesystem", "follows", run: nil, note: "another_going")
    ends!(grow, "applied")
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true)
    expect(listed(grow).last).to eq("Not started: Grow the filesystemAnother run was already going")
    expect([ text("h1"), text("#change_status") ]).to eq([ "Couldn't grow the filesystem", "Needs attention" ])
    expect(text("#change_notice .now")).to eq("The disk grew to 40 GB, but its filesystem may not have.")
    expect(text("#change_notice .why")).to eq("Another run was already going, and it may have started without this change.")
    expect(page.at_css("#follow_up form")["action"]).to eq(mount_volumes_path(Instance.last))
    volumes!(grow, "succeeded")
    expect(listed(grow).last).to eq("Done: Grow the filesystem")
  end

  # SYSTEM-DISK-GROW (owner, 2026-12-23).
  describe "a system disk's Grow" do
    let(:disk) { applying!("resize", title: "Grow db-1's system disk", files: [ { "write" => write.merge("disk_gb" => 60) } ]) }
    let(:follow) { root_run!("failed") }

    def root_run!(state) = run!(disk, "system_disk", state:, parameters: { "change_request" => nil, "instance" => "db-1" })

    before do
      %w[final_checks resize_instance].each { step!(disk, _1) }
      step!(disk, "grow_root", "follows", run: follow)
      ends!(disk, "applied")
    end

    it "isn't done until its filesystem is, and offers that again" do
      RunLogLine.create!(run: follow, position: 1, stream: "console", text: "Failed: db-1's filesystem wasn't grown: partition sda2 is in the way.")
      instance = Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true)
      expect(listed(disk).last).to eq("Failed: Grow the filesystem")
      expect([ text("h1"), text("#change_status") ]).to eq([ "Couldn't grow the filesystem", "Needs attention" ])
      expect(text("#change_notice")).to eq("The disk grew to 60 GB, but its filesystem didn't. db-1's filesystem wasn't grown: partition sda2 is in the way. Try again")
      expect(page.at_css("#follow_up form")["action"]).to eq(grow_filesystem_instance_path(instance))
      expect(page.at_css("#follow_up").text).not_to include(SystemDisk::MOVES_SWAP)
      instance.update!(system_disk: { "layout" => "swap", "unused" => 1, "why" => nil })
      show(disk)
      expect(page.at_css("#follow_up").text).to include(SystemDisk::MOVES_SWAP)
      root_run!("succeeded")
      show(disk)
      expect([ text("h1"), text("#change_status") ]).to eq([ "Grew db-1's system disk", "Done" ])
    end

    it "asks for nothing once a rebuild made the instance again" do
      later!("rebuild")
      show(disk)
      expect(page.at_css("#follow_up form")).to be_nil
      expect(text("#change_status")).not_to eq("Needs attention")
    end

    it "from before the console did it, has no such step" do
      disk.steps.where(name: "grow_root").delete_all
      expect(listed(disk)).to eq([ "Done: Final checks", "Done: Grow the system disk" ])
      expect(text("#change_status")).to eq("Done")
    end
  end

  describe "a run that follows, failed, once its instance" do
    before do
      %w[final_checks shut_down grow_disk start_instance].each { step!(grow, _1) }
      step!(grow, "grow_filesystem", "follows", run: volumes!(grow, "failed"))
      ends!(grow, "applied")
    end

    it "moved, is retried and looked up where the instance is now" do
      new_tenant!("shop")
      later!("move", source_root: "legacy/fleet", root: "shop")
      instance = Instance.create!(tenant: "shop", name: "db-1", address: "module.db-1", in_git: true, in_state: true)
      show(grow)
      expect(text("#change_status")).to eq("Needs attention")
      expect(page.at_css("#follow_up form")["action"]).to eq(mount_volumes_path(instance))
      run!(grow, "volumes", root: "shop", state: "succeeded", parameters: { "change_request" => nil, "instance" => "db-1" })
      show(grow)
      expect(text("#change_status")).to eq("Done")
    end

    it "was retired, says so and asks for nothing, whatever a new instance of the name does" do
      later!("retire")
      Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true)
      volumes!(grow, "succeeded")
      expect(listed(grow).last).to eq("Failed: Grow the filesystem")
      expect([ text("h1"), text("#change_status") ]).to eq([ "Couldn't grow the filesystem", "Not finished" ])
      expect(text("#change_notice .now")).to eq("db-1 is gone, so there's nothing left to do here.")
      expect(page.at_css("#follow_up")).to be_nil
    end

    it "was removed outside the console and its name taken by a new one, isn't followed as that one" do
      later!("request")
      Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true)
      volumes!(grow, "succeeded")
      show(grow)
      expect([ text("#change_status"), text("#change_notice .now") ]).to eq([ "Not finished", "db-1 is gone, so there's nothing left to do here." ])
      expect(page.at_css("#follow_up")).to be_nil
    end

    it "is no longer found, says so; and one not listed yet has no button, nor the words that go with it" do
      show(grow)
      expect(text("#change_status")).to eq("Needs attention")
      expect(text("#follow_up")).to eq("")
      Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", removed_at: Time.current)
      show(grow)
      expect(text("#change_status")).to eq("Not finished")
    end
  end

  describe "a move whose instance vSphere wouldn't restart" do
    let(:move) { applying!("move", root: "shop", source_root: "legacy/fleet", merge_sha: "c" * 40, move_step: "restarted") }

    before do
      new_tenant!("shop")
      %w[final_checks connect release outbound_rules].each { step!(move, _1) }
      step!(move, "restart_instance", note: "restart_by_hand")
      step!(move, "new_address", "running")
    end

    it "asks for the restart while it waits for the address, and not after" do
      expect(listed(move)[4..5]).to eq([ "Waiting: Restart db-1vSphere wouldn't restart it. Restart it yourself now, if you haven't already.", "In progress: Get its new address" ])
      move.steps.last.update!(state: "done")
      move.update_columns(move_step: "addressed")
      expect(listed(move)[4]).to eq("Done: Restart db-1vSphere wouldn't restart it")
    end

    it "doesn't say it restarted when it stops there, nor in the attempt that resumes" do
      ends!(move, "failed", failure: "db-1 has no address")
      show(move)
      expect(text("#change_notice .now")).to eq("db-1 is on shop's network, but vSphere wouldn't restart it. Restart it yourself if you haven't already, then resume.")
      move.update_columns(state: "applying", apply_run_id: run!(move).id)
      step!(move.reload, "final_checks", "running")
      expect(listed(move)[4]).to start_with("Waiting: Restart db-1")
    end
  end

  it "looks its earlier steps up once for a resumed move, however many there are" do
    new_tenant!("shop")
    move = applying!("move", root: "shop", source_root: "legacy/fleet", merge_sha: "c" * 40, move_step: "addressed")
    %w[final_checks connect release outbound_rules restart_instance new_address].each { step!(move, _1) }
    move.apply_run.update!(state: "failed", failure_reason: "interrupted", finished_at: 1.minute.ago)
    move.update_columns(apply_run_id: run!(move).id)
    step!(move.reload, "final_checks", "running")
    queries = []
    ActiveSupport::Notifications.subscribed(->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "change_steps"') }, "sql.active_record") { ChangeSteps.new(move).to_a }
    expect(queries.size).to eq(1)
  end

  it "is in progress while its applied apply still has runs to start" do
    step!(grow, "final_checks")
    grow.update_columns(state: "applied")
    expect(listed(grow).last).to eq("Not started: Grow the filesystem")
    expect(text("#change_status")).to eq("In progress")
  end

  it "waits with a Grow's filesystem for an instance that is off, then names the run that grew it" do
    step!(grow, "final_checks")
    step!(grow, "shut_down", note: "was_off")
    step!(grow, "grow_disk")
    ends!(grow, "applied", filesystem_ungrown_at: Time.current)
    expect(listed(grow)).to eq([ "Done: Final checks", "Done: Shut down db-1db-1 was off already", "Done: Grow the disk", "Waiting: Grow the filesystemOnce db-1 is running" ])
    expect(text("#change_status")).to eq("Waiting for db-1")
    volumes!(grow, "succeeded")
    grow.update_columns(filesystem_ungrown_at: nil)
    expect(listed(grow).last).to eq("Done: Grow the filesystem")
    expect(text("#change_status")).to eq("Done")
  end

  # Activity once read "Approve it" of one, though nothing waits for approval.
  it "says on every screen that a Grow waits for its instance, never that there is something to approve" do
    db = Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, power_state: "off", observed_at: 5.minutes.ago)
    %w[final_checks shut_down grow_disk].each { step!(grow, _1) }
    ends!(grow, "applied", filesystem_ungrown_at: Time.current)
    row = -> { page.css(".tn .stt").map { [ _1["class"], _1.text.squish, _1["href"] ] } }
    get activity_path
    expect(row.call).to eq([ [ "stt held", "Waiting for db-1", nil ] ])
    get activity_path(status: "in_progress")
    expect(row.call.size).to eq(1)
    get activity_path(status: "needs_you")
    expect(row.call).to eq([])
    get run_path(grow.apply_run)
    expect(page.at_css("#run_change .stt").then { [ _1["class"], _1.text.squish ] }).to eq([ "stt held", "Waiting for db-1" ])
    get instances_path
    expect(row.call).to eq([ [ "stt held", "Waiting for db-1 Volume data grew, its filesystem didn't yet; off", change_request_path(grow) ] ])
    get instances_path(show: "attention")
    expect(row.call).to eq([])
    get instance_path(db)
    expect(text("#recent_changes, [aria-labelledby=recent_heading]")).to include("Waiting for db-1")
    get root_path
    expect(page.at_css("section[aria-labelledby=recent_heading] .k")["class"]).to eq("k off")
    expect(page.css("#needs_you .bar, #needs_you .row, .bell-item").map { _1.text.squish }.grep(/data|approv/i)).to eq([])
    get legacy_tenant_path("fleet", tab: "activity")
    expect(row.call.map(&:second)).to include("Waiting for db-1")
    get tenants_path
    expect(response.body).not_to match(/Approve (it|a change)/)

    db.update!(power_state: "on")
    get instances_path
    expect(row.call.sole.second).to eq("Waiting for db-1 Volume data grew, its filesystem didn't yet")
    grow.update_columns(filesystem_ungrown_at: nil)
    volumes!(grow, "succeeded")
    get instances_path
    expect(row.call.sole.second).to eq("Healthy")
  end

  # The plans forget the filesystem once its volume is on no instance, which doesn't mean that it grew.
  it "doesn't wait for an instance that was off and is gone since, before and after a plan forgets it" do
    step!(grow, "final_checks")
    step!(grow, "shut_down", note: "was_off")
    step!(grow, "grow_disk")
    ends!(grow, "applied", filesystem_ungrown_at: Time.current)
    later!("retire")
    [ Time.current, nil ].each do |mark|
      grow.update_columns(filesystem_ungrown_at: mark)
      expect(listed(grow).last).to eq("Not started: Grow the filesystemdb-1 is gone")
      expect([ text("h1"), text("#change_status") ]).to eq([ "Volume data grew, its filesystem may not have", "Not finished" ])
      expect(text("#change_notice")).to eq("db-1 is gone, so there's nothing left to do here.")
      expect(response.body).not_to include("grows once it's running")
    end
  end

  it "shows an install that failed as done once it is retried, or a later services change installed them" do
    request = applying!("request", files: [ { "write" => write.except("volumes") }, { "services" => { "name" => "db-1" } } ])
    %w[final_checks create_instance].each { step!(request, _1) }
    install = run!(request, "service_install", state: "failed", failure_reason: "error")
    check = run!(request, "service_check", state: "succeeded", started_at: 2.minutes.ago, created_at: 2.minutes.ago, parameters: { "change_request" => nil, "instance" => "db-1" })
    step!(request, "install_services", "follows", run: install)
    ends!(request, "applied")
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true)
    show(request)
    expect(text("h1")).to eq("Couldn't install db-1's services")
    expect(text("#change_notice")).to eq("db-1 is created, but its services aren't all installed. The worker hit an error Go to its Services tab")
    expect(page.css("#technical_details .runs a").map(&:text)).to include("Service check ##{check.id}")
    later = applying!("services", target_path: "tf-config/projects/fleet/instance_db-1.services.yml", files: [ { "services" => { "name" => "db-1", "services" => {} } } ])
    ends!(later, "applied")
    expect(listed(request).last).to eq("Done: Install its services")
    expect(text("#change_status")).to eq("Done")
  end

  it "has a rebuild's services wait for its volumes, and retries those as its Settings tab does" do
    rebuild = applying!("rebuild")
    %w[final_checks shut_down replace_instance].each { step!(rebuild, _1) }
    volumes = run!(rebuild, "volumes", state: "failed", failure_reason: "exit_status", parameters: { "instance" => "db-1" })
    step!(rebuild, "check_volumes", "follows", run: volumes)
    ends!(rebuild, "applied", services_plan_hash: "f" * 64)
    instance = Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true)
    expect(listed(rebuild).last(2)).to eq([ "Failed: Check its volumes", "Not started: Install its services" ])
    expect(text("#change_notice .now")).to eq("db-1 is rebuilt, but its volumes may not be mounted.")
    expect(page.at_css("#follow_up form")["action"]).to eq(rebuild_volumes_instance_path(instance))
    expect(page.at_css("#follow_up input[name=change_request]")["value"]).to eq(rebuild.id.to_s)
    volumes.update!(state: "succeeded")
    2.times { step!(rebuild, "install_services", "follows", run: run!(rebuild, "service_install", state: _1.zero? ? "failed" : "succeeded")) } # the volumes run tried again starts it again
    expect(listed(rebuild).last(2)).to eq([ "Done: Check its volumes", "Done: Install its services" ])
  end

  describe "a rebuild whose volumes run failed" do
    let(:services) { "f" * 64 }
    let(:rebuild) { applying!("rebuild", title: "Rebuild db-1") }
    let!(:instance) { Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true) }

    before do
      %w[final_checks shut_down replace_instance].each { step!(rebuild, _1) }
      step!(rebuild, "check_volumes", "follows", run: run!(rebuild, "volumes", state: "failed", parameters: { "instance" => "db-1" }))
      ends!(rebuild, "applied", services_plan_hash: services, host_key_retrust_at: Time.current)
    end

    def moves!
      new_tenant!("shop")
      later!("move", source_root: "legacy/fleet", root: "shop", target_path: "tf-config/tenants/shop/instance_db-1.tf")
      instance.update!(tenant: "shop")
    end

    it "asks for nothing once a later rebuild was applied" do
      later!("rebuild")
      show(rebuild)
      expect([ text("h1"), text("#change_status") ]).to eq([ "Couldn't check db-1's volumes", "Not finished" ])
      expect(text("#change_notice .now")).to eq("db-1 was rebuilt again since, so there's nothing left to do here.")
      expect(page.css("#follow_up, #forget_key")).to be_empty
    end

    it "asks for nothing about its services' install either" do
      rebuild.steps.last.run.update!(state: "succeeded")
      step!(rebuild, "install_services", "follows", run: run!(rebuild, "service_install", state: "failed"))
      show(rebuild)
      expect(text("#change_status")).to eq("Needs attention")
      later!("rebuild")
      show(rebuild)
      expect([ text("h1"), text("#change_status") ]).to eq([ "Couldn't install db-1's services", "Not finished" ])
    end

    it "offers no Try again that would be refused while another rebuild was started, only where that one is" do
      later = applying!("rebuild")
      show(rebuild)
      expect(text("#change_status")).to eq("Needs attention")
      expect(page.at_css("#follow_up form")).to be_nil
      expect(text("#follow_up")).to eq("Go to its Settings tab Another rebuild was started since, so this one can't be tried again.")
      later.update_columns(state: "rejected")
      show(rebuild)
      expect(page.at_css("#follow_up form")).to be_nil
      later.destroy!
      Run.create!(job_type: "backup_now", state: "running", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1", "rebuild" => "rebuild" }, **Run.starter_columns(operator))
      show(rebuild)
      expect(text("#follow_up")).to start_with("Go to its Settings tab")
    end

    it "has neither a button nor words when it can't be tried again for another reason" do
      instance.update!(in_git: false)
      show(rebuild)
      expect(text("#follow_up")).to eq("")
    end

    it "says what to do instead once its instance moved, until its services are applied there" do
      moves!
      show(rebuild)
      expect(text("#change_status")).to eq("Needs attention")
      expect(text("#change_notice .now")).to eq("db-1 is rebuilt, but its services may not be installed.")
      expect(text("#forget_key")).to eq("The console may not know db-1's new SSH key. Forget the old one first, if you haven't already. See how")
      expect(page.at_css("#follow_up form")).to be_nil
      expect(text("#follow_up")).to eq("Go to its Services tab It moved, so this can't be tried again. Use Check now there: it shows what its services still need.")
      expect(page.at_css("#follow_up a")["href"]).to eq(instance_path(instance, tab: "services"))
      later!("services", root: "shop", target_path: "tf-config/tenants/shop/instance_db-1.services.yml", files: [ { "services" => { "name" => "db-1", "services" => {} } } ])
      show(rebuild)
      expect(text("#change_status")).to eq("Not finished")
      expect(text("#change_notice .now")).to eq("db-1 moved since, and its services were applied there, so there's nothing left to do here.")
      expect(page.css("#follow_up, #forget_key")).to be_empty
    end

    context "without services" do
      let(:services) { nil }

      it "says only that its key is to be forgotten once it moved" do
        moves!
        show(rebuild)
        expect([ text("#change_status"), text("#change_notice .now") ]).to eq([ "Not finished", "db-1 moved since, so this can't be tried again." ])
        expect(page.at_css("#forget_key a")["href"]).to eq(Runs::Reach::GUIDE)
        expect(page.at_css("#follow_up")).to be_nil
      end
    end
  end

  it "is done with a restart of containers once its instance has no Docker, which no button could restart" do
    new_tenant!("shop")
    move = applying!("move", root: "shop", source_root: "legacy/fleet", merge_sha: "c" * 40, move_step: "done", target_path: "tf-config/tenants/shop/instance_db-1.tf")
    %w[final_checks move_records].each { step!(move, _1) }
    step!(move, "restart_containers", "follows", run: nil)
    ends!(move, "applied")
    Instance.create!(tenant: "shop", name: "db-1", address: "module.db-1", in_git: true, in_state: true)
    services = InstanceService.create!(tenant: "shop", name: "db-1", state: "generated", services: { "docker" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
    show(move)
    expect([ text("#change_status"), page.at_css("#follow_up form").present? ]).to eq([ "Needs attention", true ]) # never started
    over = [ "Not finished", "db-1 has no Docker any more, so there's nothing left to do here." ]
    [ { services: { "postgres" => {} } }, { services: {} }, { services: {}, state: "none" } ].each do |main| # Docker was the only one, say
      services.update!(main)
      show(move)
      expect([ text("#change_status"), text("#change_notice .now") ]).to eq(over)
    end
    services.update!(state: "edited", problem: "it isn't YAML") # not known
    show(move)
    expect(text("#change_status")).to eq("Needs attention")
    services.destroy!
    show(move)
    expect(text("#change_status")).to eq("Needs attention")
  end

  it "says a request's failed install is a later rebuild's to finish, as that installs them again" do
    request = applying!("request", files: [ { "write" => write.except("volumes") }, { "services" => { "name" => "db-1" } } ])
    %w[final_checks create_instance].each { step!(request, _1) }
    step!(request, "install_services", "follows", run: run!(request, "service_install", state: "failed"))
    ends!(request, "applied")
    later!("rebuild")
    show(request)
    expect([ text("#change_status"), text("#change_notice .now") ]).to eq([ "Not finished", "db-1 was rebuilt since, so there's nothing left to do here." ])
  end

  it "says a move's failed restart of its containers is done with once its instance is rebuilt" do
    new_tenant!("shop")
    move = applying!("move", root: "shop", source_root: "legacy/fleet", merge_sha: "c" * 40, move_step: "done", target_path: "tf-config/tenants/shop/instance_db-1.tf")
    %w[final_checks move_records].each { step!(move, _1) }
    step!(move, "restart_containers", "follows", run: run!(move, "services_restart", state: "failed", parameters: { "change_request" => nil, "instance" => "db-1" }))
    ends!(move, "applied")
    show(move)
    expect(text("#change_status")).to eq("Needs attention")
    later!("rebuild", root: "shop", target_path: "tf-config/tenants/shop/instance_db-1.tf")
    show(move)
    expect([ text("#change_status"), text("#change_notice .now") ]).to eq([ "Not finished", "db-1 was rebuilt since, so there's nothing left to do here." ])
    expect(page.at_css("#follow_up")).to be_nil
  end

  it "shows Fleet Security's part from what the change says of it" do
    retire = applying!("retire")
    %w[final_checks delete_instance].each { step!(retire, _1) }
    run = run!(retire, "fleet_retire", state: "queued")
    ends!(retire, "applied", fleet_state: "retiring", fleet_run_id: run.id)
    expect(listed(retire).last).to eq("Waiting: Retire its host in Fleet Security")
    expect(text("#change_status")).to eq("In progress")
    { "retired" => [ "Done: Retire its host in Fleet Security", "Done" ], "by_hand" => [ "Done: Retire its host in Fleet SecurityRetire it there yourself", "Done" ],
      "retire_failed" => [ "Failed: Retire its host in Fleet Security", "Needs attention" ] }.each do |state, (line, status)|
      run.update!(state: "succeeded")
      retire.update_columns(fleet_state: state)
      expect(listed(retire).last).to eq(line)
      expect(text("#change_status")).to eq(status)
    end
    retire.update_columns(fleet_state: "retiring") # its run ended without saying
    expect(listed(retire).last).to start_with("Failed")
    expect(text("#change_status")).to eq("Needs attention")
    expect(text("#fleet_cmdb .now")).to eq("db-1 is gone. Its host may not be retired in Fleet Security.")
    expect(page.at_css("#retire_fleet_host")).to be_present
    retire.update_columns(fleet_state: "retire_failed")
    # Its own row, listed until the next plan, isn't its name in use: it can be tried again at once.
    row = Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, observed_at: 1.hour.ago)
    expect(listed(retire).last).to eq("Failed: Retire its host in Fleet Security")
    expect([ text("#change_status"), page.at_css("#retire_fleet_host").present? ]).to eq([ "Needs attention", true ])
    row.update!(observed_at: Time.current) # seen since: another instance has the name
    expect(listed(retire).last).to eq("Failed: Retire its host in Fleet Security")
    expect([ text("#change_status"), page.at_css("#retire_fleet_host") ]).to eq([ "Needs attention", nil ])
    expect(text("#fleet_cmdb")).to include("db-1 is in use again, so the console won't retire this host.")
    row.destroy!
    retire.steps.where(name: "delete_instance").delete_all
    expect(listed(retire)).to eq([ "Done: Final checks" ])
  end

  it "links a tenant's page for its interface, whose later runs count unless another change's" do
    tenant = new_tenant!("shop", state: "awaiting_assignment")
    change = applying!("tenant", root: "network", files: [ { "tenants" => { "tenant" => "shop", "step" => "create", "entries" => [] } } ])
    %w[final_checks prepare_tenant host_network firewall_network].each { step!(change, _1) }
    step!(change, "assign_interface", "follows", run: run!(change, "tenant_assign", root: "shop", state: "failed", failure_reason: "refused", parameters: { "change_request" => nil }))
    ends!(change, "applied")
    show(change)
    expect(text("h1")).to eq("Couldn't assign shop's interface")
    expect(page.at_css("#follow_up a")["href"]).to eq("/tenants/shop")
    later = run!(change, "tenant_assign", root: "shop", state: "succeeded", parameters: { "change_request" => nil })
    others = step!(grow, "assign_interface", "follows", run: later)
    show(change)
    expect(text("#change_status")).to eq("Needs attention")
    others.destroy!
    show(change)
    expect(text("#change_status")).to eq("Done")
    tenant.destroy!
  end

  it "shows a resumed move whole: what an earlier attempt did, then where this one goes on" do
    new_tenant!("shop")
    InstanceService.create!(tenant: "shop", name: "db-1", state: "generated", services: { "docker" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
    move = applying!("move", root: "shop", source_root: "legacy/fleet", merge_sha: "c" * 40, move_step: "forgotten")
    %w[final_checks connect].each { step!(move, _1) } # the release from before steps were recorded, say
    move.apply_run.update!(state: "failed", failure_reason: "interrupted", finished_at: 1.minute.ago)
    move.update_columns(apply_run_id: run!(move).id)
    step!(move.reload, "final_checks", "running")
    expect(listed(move).first(4)).to eq([ "In progress: Final checks", "Done: Connect db-1 to shop's network", "Done: Release it from fleet (Legacy)Done earlier", "Not started: Move its outbound rules" ])
    expect(page.at_css("#move_holds")).to be_present
    move.steps.last.update!(state: "done")
    step!(move, "outbound_rules", note: "no_rules")
    step!(move, "restart_instance", note: "there_already")
    expect(listed(move)[3..5]).to eq([ "Done: Move its outbound rulesNo outbound rules to move", "Done: Restart db-1It was on the new network already", "Not started: Get its new address" ])
    %w[new_address dns_name move_records].each { step!(move, _1) }
    restart = run!(move, "services_restart", state: "failed", failure_reason: "exit_status", parameters: { "change_request" => nil, "instance" => "db-1" })
    step!(move, "restart_containers", "follows", run: restart)
    ends!(move, "applied")
    instance = Instance.create!(tenant: "shop", name: "db-1", address: "module.db-1", in_git: true, in_state: true)
    show(move)
    expect(text("#change_notice .now")).to eq("db-1 is in shop. Its containers may still use the old network settings.")
    expect(page.at_css("#follow_up form")["action"]).to eq(restart_services_instance_path(instance))
    expect(page.at_css("#move_done")).to be_nil
  end

  describe "a step's log" do
    def line!(run, position, text) = RunLogLine.create!(run:, position:, stream: "out", text:)

    def log(change, key, frame: false)
      get change_request_step_path(change, key), headers: frame ? { "Turbo-Frame" => "step_#{key}_frame" } : {}
      expect(response).to have_http_status(:ok)
      page.css("[role=log] li").map(&:text)
    end

    before do
      6.times { line!(grow.apply_run, _1 + 1, "line #{_1 + 1}") }
      step!(grow, "final_checks", first_line: 1, last_line: 2)
      step!(grow, "shut_down", "running", first_line: 3)
    end

    it "is its own lines, live while it is in progress, in its frame or as a page of its own" do
      expect(log(grow, "final_checks", frame: true)).to eq([ "line 1", "line 2" ])
      expect(page.at_css("turbo-cable-stream-source")).to be_nil
      expect(page.at_css("[role=log]").attributes.transform_values(&:value)).to include("aria-live" => "off", "aria-label" => "Log of Final checks", "id" => "step_final_checks_log")
      expect(page.at_css("[data-controller=log-scroll]")["data-log-scroll-live-value"]).to eq("false") # no Auto-scroll
      expect(log(grow, "shut_down")).to eq([ "line 3", "line 4", "line 5", "line 6" ])
      expect(page.at_css("[role=log]")["id"]).to eq("step_shut_down_log") # the same once it ends
      expect(page.at_css("[role=log]")["class"].split).to include("run_#{grow.apply_run_id}_log") # where RunLog appends
      expect(page.at_css("turbo-cable-stream-source")).to be_present
      expect(text("h1")).to eq("Shut down db-1, change ##{grow.id}")
      expect(page.at_css("a[href='#{change_request_path(grow)}']").text).to eq("Change ##{grow.id}")
    end

    it "is the newest, with how many earlier ones there are" do
      stub_const("RunsController::LOG_TAIL", 3)
      expect(log(grow, "shut_down")).to eq([ "line 4", "line 5", "line 6" ])
      expect(text(".chg-step-log .hint")).to eq("1 earlier line not shown; the newest 3 are below.")
    end

    it "says how many lines came after the last step, and where they are" do
      grow.steps.last.update!(state: "done", last_line: 4)
      log(grow, "final_checks")
      expect(page.css(".chg-step-log > p")).to be_empty
      expect(log(grow, "shut_down")).to eq([ "line 3", "line 4" ])
      expect(text(".chg-step-log > p")).to eq("2 more lines came after it, in the run's full log.")
      expect(page.at_css(".chg-step-log > p a")["href"]).to eq(run_path(grow.apply_run))
    end

    it "is a following run's whole log, or says nothing was logged; and nothing for a step without one" do
      follow = volumes!(grow, "succeeded")
      line!(follow, 1, "mounted")
      step!(grow, "grow_filesystem", "follows", run: follow)
      expect(log(grow, "grow_filesystem")).to eq([ "mounted" ])
      follow.log_lines.delete_all
      expect(log(grow, "grow_filesystem")).to be_empty
      expect(text(".chg-step-log > p")).to eq("Nothing was logged.")
      %w[grow_disk made_up].each do |key|
        get change_request_step_path(grow, key)
        expect(response).to have_http_status(:not_found)
      end
    end
  end
end
