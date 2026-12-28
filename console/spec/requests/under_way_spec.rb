require "rails_helper"

# Work under way, and its end (UX-UNDER-WAY; the owner's picks from the audit, 2026-12-27): one line on the page of what it
# is about, how long such work usually takes, a failed change that stays until it is dealt with, and links to the instance.
RSpec.describe "Work under way", :signed_in, type: :request do
  include_context "maintenance records"

  let!(:shop) { new_tenant!("shop", root_written: true, interface_identifier: "opt8") }
  let!(:web) { instance!("web-1", tenant: "shop") }

  def page = Nokogiri::HTML(response.body)

  def text(css) = page.at_css(css)&.text&.squish

  def show(path = instance_path(web)) = (get(path) && page)

  def bell = page.css(".bell-panel .bell-item, .bell-panel li").map { _1.text.squish }

  # A change of web-1's file, with the run that is at work on it.
  def change!(kind = "resize", name: "web-1", title: "#{kind.capitalize} #{name}", state: "applying", run: "running", since: 6.minutes.ago, **attributes)
    file = { "write" => { "name" => name, "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40 } }
    change = ChangeRequest.new(root: "shop", kind:, title:, state:, files: [ kind == "retire" ? { "delete" => "tf-config/tenants/shop/instance_#{name}.tf" } : file ], approved_plan_hash: ("a" * 64 if state == "applying"), **ChangeRequest.requested_by(operator), **attributes)
    change.target_path = "tf-config/tenants/shop/instance_#{name}.tf"
    change.save!(validate: false)
    if run
      job = Run.create!(job_type: state == "applying" ? "apply" : "propose", root: "shop", state: run, parameters: { "root" => "shop", "change_request" => change.id }, created_at: since, started_at: (since unless run == "queued"), heartbeat_at: Time.current, **Run.starter_columns(operator))
      change.update_columns(apply_run_id: job.id) if state == "applying"
    end
    change
  end

  # Past runs that succeeded, each this long.
  def took!(job_type, *minutes, **parameters)
    minutes.each_with_index { |min, i| Run.create!(job_type:, root: "shop", state: "succeeded", parameters: { "root" => "shop", **parameters.stringify_keys }, started_at: (100 + i).hours.ago, finished_at: (100 + i).hours.ago + min.minutes, **Run.starter_columns(operator)) }
  end

  before { Heartbeat.beat!("worker") }

  describe "a change under way" do
    it "is one line under the header on every tab, with what it does, for how long, and its page" do
      change = change!("retire")
      ChangeStep.create!(change_request: change, run: change.apply_run, apply_run_id: change.apply_run_id, name: "final_checks", state: "running", started_at: 6.minutes.ago)
      %w[overview services disks settings].each do |tab|
        show(instance_path(web, tab:))
        expect(text("#change_#{change.id}_line .msg")).to eq("Retiring web-1: final checks, 6 min")
        expect(page.at_css("#change_#{change.id}_line .end a")["href"]).to eq(change_request_path(change))
      end
      expect(page.css("turbo-cable-stream-source").size).to eq(3) # the instance's, the runs' and its steps'
      expect(page.at_css("#change_#{change.id}_line [role=status]").text).not_to match(/min/) # the clock isn't read out
      show(instance_path(instance!("db-1", tenant: "shop")))
      expect(page.at_css(".act-line")).to be_nil
    end

    it "says what it waits for, and why nothing starts" do
      line = ->(change) { show && text("#change_#{change.id}_line .msg") }
      change = change!(state: "proposing", run: "queued", since: 2.minutes.ago)
      expect(line.(change)).to eq("Resize web-1: waiting to be checked, 2 min")
      Heartbeat.update_all(beat_at: 1.hour.ago)
      expect(line.(change)).to eq("Resize web-1: waiting to be checked, 2 min. Nothing starts now: see why")
      Heartbeat.beat!("worker")
      Run.last.update!(state: "running", started_at: 10.seconds.ago)
      expect(line.(change)).to match(/\AResize web-1: being checked, 1\d s\z/)
      change.update_columns(state: "waiting_for_approval")
      expect(line.(change)).to be_nil # the banner has it
      change.update_columns(state: "applying", apply_run_id: Run.last.id, approved_plan_hash: "a" * 64)
      Run.last.update_columns(job_type: "apply", state: "queued")
      expect(line.(change)).to start_with("Resize web-1: waiting to start, 2 min")
      Run.last.update_columns(state: "running", ci_wait: { "state" => "pending", "said" => "x" })
      expect(line.(change)).to start_with("Resize web-1: waiting for tests to pass, 2 min")
      Run.last.update_columns(ci_wait: { "state" => "behind", "said" => "Waiting for run #0" })
      expect(line.(change)).to start_with("Resize web-1: waiting for an earlier change to finish")
      other = change!(name: "db-1", title: "Grow db-1")
      Run.find(change.apply_run_id).update_columns(ci_wait: { "state" => "behind", "said" => "Waiting for apply ##{other.apply_run_id}" })
      expect(line.(change)).to start_with("Resize web-1: waiting for Grow db-1's system disk to finish")
    end

    it "is on its tenant's page too, its instances' among them, three with a line each" do
      changes = %w[web-1 db-1 app-1 job-1].map { change!(name: _1) }
      change!(name: "web-1", state: "applied", run: nil)
      show(tenant_path("shop"))
      expect(page.css(".under-way .act-line").map { _1["id"] }).to eq(changes.reverse.first(3).map { "change_#{_1.id}_line" })
      expect(page.at_css(".more-under-way a").then { [ _1.text, _1["href"] ] }).to eq([ "1 more under way", activity_path(tenant: "shop", status: "in_progress") ])
      expect(page.at_css("turbo-cable-stream-source")).to be_present
      show(tenant_path("shop", tab: "settings")) # where a name is typed
      expect(page.css(".under-way .act-line").size).to eq(3)
      expect(page.css("turbo-cable-stream-source")).to be_empty
    end
  end

  describe "how long it usually takes" do
    it "is the middle of the last runs of the same work, and nothing while there are too few" do
      kind = change!(state: "applied", run: nil)
      change = change!
      took!("apply", 2, 9, 7, 30, change_request: kind.id)
      took!("apply", 1, 1, 1, change_request: change!("retire", name: "db-1", state: "applied", run: nil).id) # another kind
      Run.create!(job_type: "apply", root: "shop", state: "failed", failure_reason: "error", parameters: { "change_request" => kind.id }, started_at: 1.day.ago, finished_at: 1.day.ago + 1.hour, **Run.starter_columns(operator))
      show
      expect(text("#change_#{change.id}_line .msg")).to eq("Resizing web-1, 6 min")
      took!("apply", 8, change_request: kind.id)
      show
      expect(text("#change_#{change.id}_line .msg")).to eq("Resizing web-1, 6 min, usually about 8 min")
      show(change_request_path(change))
      expect(text("#change_progress")).to include("It usually takes about 8 min in all.")
      show(run_path(change.apply_run))
      expect(text("#run_facts")).to include("usually about 8 min")
      Run.create!(job_type: "apply", root: "shop", state: "succeeded", parameters: { "change_request" => kind.id }, started_at: 1.hour.ago, **Run.starter_columns(operator)) # no end recorded
      expect(UsualTime.words(change.apply_run)).to eq("about 8 min")
      ChangeStep.create!(change_request: change, run: change.apply_run, apply_run_id: change.apply_run_id, name: "final_checks", state: "running", started_at: 1.minute.ago)
      show(change_request_path(change)) # its steps say where it is
      expect(text(".chg-meta")).to include("usually takes about 8 min")
    end

    it "isn't said while it waits, to start or for another, which takes as long as it takes" do
      kind = change!(state: "applied", run: nil)
      took!("apply", 8, 8, 8, 8, 8, change_request: kind.id)
      took!("propose", 2, 2, 2, 2, 2, change_request: kind.id)
      change = change!(run: "queued")
      job = change.apply_run
      said = -> { [ instance_path(web), change_request_path(change), run_path(job) ].map { show(_1).at_css("main").text.include?("usually") } }
      expect(said.()).to eq([ false, false, false ])
      job.update_columns(state: "running", started_at: 1.minute.ago, ci_wait: { "state" => "pending", "said" => "x" })
      expect(said.()).to eq([ false, false, false ])
      job.update_columns(ci_wait: nil)
      expect(said.()).to eq([ true, true, true ])
      job = change!(name: "db-1", state: "proposing", run: "queued").latest_run
      show(change_request_path(ChangeRequest.last))
      expect(text("#change_progress p")).to eq("You can approve once this is checked.")
      job.update_columns(state: "running", started_at: 1.minute.ago)
      show(change_request_path(ChangeRequest.last))
      expect(text("#change_progress p")).to eq("You can approve once this is checked. It usually takes about 2 min.")
    end

    it "is said while a change is checked, and of a reboot" do
      kind = change!(state: "applied", run: nil)
      took!("propose", 0.5, 0.4, 0.5, 0.6, 0.3, change_request: kind.id)
      change = change!(state: "proposing")
      show(change_request_path(change))
      expect(text("#change_progress")).to start_with("You can approve once this is checked. It usually takes under a minute.")
      took!("reboot", 1, 2, 2, 2, 3)
      expect(UsualTime.words(Run.new(job_type: "reboot", state: "running"))).to eq("about 2 min")
      expect(UsualTime.words(Run.new(job_type: "image_build", state: "running", parameters: { "image" => "debian13" }))).to be_nil
      expect(UsualTime.words(nil)).to be_nil
    end
  end

  describe "a change that failed before anything was done" do
    let!(:change) { change!("retire", state: "failed", run: nil, failure: "the plan would also delete web-2") }

    # What the bell, the Overview, Activity's filter, Instances and Settings say of it.
    def said
      show(root_path)
      found = { bell: text("section[aria-labelledby=bell_apply]")&.include?("Retire web-1") || false, overview: text("#needs_you")&.include?("Retire web-1 can't go ahead") || false }
      show(activity_path(status: "needs_attention"))
      found[:activity] = page.css("main").text.include?("Retire web-1")
      show(instances_path)
      found[:instances] = text("#instance_#{web.id} .stt")
      show(instance_path(web, tab: "settings"))
      found.merge(banner: text("#needs_you_banner strong"), settings: page.css("main").text.include?("The retire failed"))
    end

    it "is told of everywhere until it is dismissed, which is audited" do
      expect(said).to eq(bell: true, overview: true, activity: true, instances: "Change didn't finish Retire web-1", banner: "Change didn't finish", settings: true)
      show(change_request_path(change))
      expect([ text("#change_status"), page.css("#change_notice a, #change_notice button").map(&:text) ]).to eq([ "Needs attention", [ "Make it again", "Dismiss" ] ])
      post dismiss_change_request_path(change)
      expect(response).to redirect_to(change_request_path(change))
      expect(change.reload).to have_attributes(state: "failed", dismissed_by_label: operator.email)
      expect(AuditEvent.where(action: "change_request.dismissed").sole.target_label).to include("Retire web-1")
      expect(said).to eq(bell: false, overview: false, activity: false, instances: "Healthy", banner: nil, settings: false)
      show(change_request_path(change))
      expect([ text("#change_status"), page.at_css("#dismiss") ]).to eq([ "Not done", nil ])
      post dismiss_change_request_path(change) # again
      expect(AuditEvent.where(action: "change_request.dismissed").count).to eq(1)
    end

    it "is over once it is made again, or once its instance is gone" do
      later = change!("retire", state: "proposing")
      later.supersede_earlier!(actor: operator)
      expect(ChangePage.needing_attention).to be_empty
      other = change!(name: "db-1", state: "failed", run: nil, failure: "x")
      expect(ChangePage.needing_attention).to be_empty # no db-1
      instance!("db-1", tenant: "shop")
      expect(ChangePage.needing_attention.map(&:change)).to eq([ other ])
    end

    it "is over for a kind that isn't replaced by its file, once one of the same is made after it" do
      made = ->(tenant, state) { ChangeRequest.new(root: "network", kind: "tenant", title: "Create tenant #{tenant} (private)", state:, failure: "x", files: [ { "tenants" => { "tenant" => tenant, "step" => "create", "entries" => [] } } ], target_path: "tf-config/projects/network/tenants.tf", **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) } }
      change.dismiss!(actor: operator)
      failed = made.("lab", "failed")
      made.("dev", "rejected")
      expect(ChangePage.needing_attention.map(&:change)).to eq([ failed ])
      made.("lab", "proposing")
      expect(ChangePage.needing_attention).to be_empty
    end

    it "can't be dismissed while it is half done or its instance may be off: it stays until it is made again" do
      half = change!("services", state: "failed", run: nil, failure: "the play failed", touched_at: 1.hour.ago)
      off = change!("rebuild", state: "failed", run: nil, failure: "x", volume_powered_off_at: 1.hour.ago)
      [ half, off ].each do |one|
        show(change_request_path(one))
        expect([ text("#change_status"), page.at_css("#dismiss") ]).to eq([ "Needs attention", nil ])
        expect(one.dismiss!(actor: operator)).to be(false)
      end
      expect(page.at_css("#power_checked")).to be_present
      expect(ChangePage.needing_attention.map(&:change)).to eq([ change, half, off ])
      expect(AuditEvent.where(action: "change_request.dismissed")).to be_empty
      off.power_checked!(actor: operator)
      expect(off.dismiss!(actor: operator)).to be(true)
      expect(ChangePage.needing_attention.map(&:change)).to eq([ change, half ])
    end

    it "is read as before while it goes on again, or can: the mark is of one that is over" do
      change.update_columns(dismissed_at: 1.day.ago, pr_number: 12, approved_at: 2.days.ago, head_sha: "b" * 40, failure: "x")
      settings = -> { InstanceSettings.new(instance: web).then { [ _1.status(:retire)&.state, _1.under_way ] } }
      expect(settings.()).to eq([ :failed, nil ]) # Try again is offered
      expect(change.plan_again!(actor: operator)).to be(true)
      expect(change.reload).to have_attributes(state: "proposing", dismissed_at: nil)
      expect(settings.()).to eq([ :proposing, :retire ])
      change.update_columns(dismissed_at: 1.day.ago, state: "applying", approved_plan_hash: "a" * 64) # however it went on
      expect(settings.()).to eq([ :applying, :retire ])
    end

    it "is over on its instance's Settings too, whichever change it was" do
      rebuild = change!("rebuild", state: "failed", run: nil, failure: "x")
      status = -> { RebuildRequest.new(instance: web).status&.state }
      expect(status.()).to eq(:failed)
      rebuild.dismiss!(actor: operator)
      expect(status.()).to be_nil
    end

    it "stays once its instance is gone while a volume that it disconnected is there" do
      volume = Volume.create!(tenant: "shop", address: "module.db-1.vsphere_virtual_disk.data", path: "volumes/db-1/data.vmdk", name: "data", instance_name: "db-1", observed_at: Time.current)
      change.dismiss!(actor: operator)
      deleting = change!("volume_delete", name: "db-1", state: "failed", run: nil, failure: "x", volume_path: volume.path)
      detaching = change!("volume_detach", name: "db-1", state: "failed", run: nil, failure: "x", volume_path: volume.path)
      listed = -> { ChangePage.needing_attention.map(&:change) }
      expect(listed.()).to be_empty # nothing was done
      ChangeRequest.where(id: [ deleting, detaching ]).update_all(touched_at: 1.hour.ago)
      expect(listed.()).to eq([ deleting, detaching ])
      volume.update!(instance_name: nil) # detached, then
      expect(listed.()).to eq([ deleting ])
      volume.update!(removed_at: Time.current)
      expect(listed.()).to be_empty
    end

    it "is asked about in the same few queries however many there are" do
      count = lambda do |&work|
        queries = 0
        seen = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| queries += 1 unless payload[:name].in?([ "SCHEMA", "TRANSACTION" ]) || payload[:cached] }
        work.call
        queries
      ensure
        ActiveSupport::Notifications.unsubscribe(seen)
      end
      tenant = ->(name) { ChangeRequest.new(root: "network", kind: "tenant", title: "Create tenant #{name} (private)", state: "failed", failure: "x", files: [ { "tenants" => { "tenant" => name, "step" => "create", "entries" => [] } } ], target_path: "tf-config/projects/network/tenants.tf", **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) } }
      tenant.("lab-0")
      change!("resize", name: "gone", state: "failed", run: nil, failure: "x")
      show
      few = count.() { show }
      8.times { |i| change!("resize", name: "gone-#{i}", state: "failed", run: nil, failure: "x") && tenant.("lab-#{i + 1}") }
      expect(count.() { show }).to eq(few)
      expect(ChangePage.needing_attention.size).to eq(10)
    end

    it "needs someone again when it fails again" do
      change.update_columns(state: "proposing", dismissed_at: 1.day.ago, dismissed_by_label: "x")
      change.failed!(from: "proposing", message: "again")
      expect(change.reload).to have_attributes(dismissed_at: nil, unanswered?: true)
    end
  end

  describe "what is done" do
    it "leads to its instance, on the tab where it shows" do
      done = change!(state: "applied", run: nil)
      show(change_request_path(done))
      expect(page.at_css("#change_done a").then { [ _1.text, _1["href"] ] }).to eq([ "Open web-1", instance_path(web) ])
      expect(page.css(".chg-meta a").map { [ _1.text, _1["href"] ] }).to eq([ [ "web-1", instance_path(web) ], [ "shop", tenant_path("shop") ] ])
      grown = change!("volume_grow", title: "Grow data on web-1", state: "applied", run: nil, volume_path: "[ds] web-1/data.vmdk")
      allow_any_instance_of(ChangeSteps).to receive(:filesystem_left?).and_return(false)
      show(change_request_path(grown))
      expect(page.at_css("#change_done a")["href"]).to eq(instance_path(web, tab: "disks"))
      gone = change!("retire", name: "db-9", state: "applied", run: nil)
      show(change_request_path(gone))
      expect(page.at_css("#change_done")).to be_nil
    end

    it "is a run's way back, too: to the tab it was started on" do
      { "reboot" => nil, "backup_now" => "postgres", "size_check" => "disks" }.each do |type, tab|
        run = Run.create!(job_type: type, root: "shop", state: "succeeded", parameters: { "tenant" => "shop", "instance" => "web-1" }, started_at: 1.minute.ago, finished_at: Time.current, **Run.starter_columns(operator))
        show(run_path(run))
        expect(page.at_css("a.back").then { [ _1.text.squish, _1["href"] ] }).to eq([ "web-1", instance_path(web, tab:) ])
        expect(text("#run_facts")).to include("web-1 in shop")
      end
      switch!("on", on: instance!("tunnel-1", tenant: "shop"), state: "succeeded")
      show(run_path(Run.last))
      expect(text("a.back")).to eq("web-1") # the app's, not the tunnel's
      run = Run.create!(job_type: "alias_sync", state: "succeeded", parameters: {}, **Run.starter_columns(operator))
      show(run_path(run))
      expect(text("a.back")).to eq("Checks and backups")
    end
  end

  it "says how long in the words the page counts on in" do
    expect([ 0, 59, 60, 3599, 3600, 3660, 7325 ].map { helper.elapsed_words(_1) }).to eq([ "0 s", "59 s", "1 min", "59 min", "1 h", "1 h 1 min", "2 h 2 min" ])
  end

  def helper = ApplicationController.helpers
end
