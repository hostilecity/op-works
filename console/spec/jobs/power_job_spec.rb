require "rails_helper"

# Stopping and starting an instance (INSTANCE-POWER, FR-2.5), against stand-ins for ssh and vSphere (support/reboots.rb): every
# way one ends, the worker killed at each step, and what is kept on the instance. No instance is reached, and no power is cut.
RSpec.describe Runs::PowerJob do
  include_context "a rebooting instance"

  # What vSphere says of its power, by the seconds since the press: a state, or an exception to raise.
  attr_accessor :power

  let(:guest) { instance_double(VsphereGuestinfo, shutdown_guest: true, power_on: true) } # nothing else may be asked of it

  before do
    vsphere!
    access!
    self.tools = ->(_) { true }
    self.ssh = ->(_) { [ old_boot, 90_000 ] }
    self.power = ->(t) { t < 60 ? "poweredOn" : "poweredOff" }
    allow(guest).to receive(:power_state) { power.call(passed).then { _1.is_a?(Exception) ? raise(_1) : _1 } }
    allow_any_instance_of(described_class).to receive(:pause) { |_job, seconds| travel(passed < 100 ? seconds : 25) }
  end

  def turn(to, instance = web) = perform_power(PowerRequest.new(instance: instance.reload, turn: to).submit!(actor: operator))

  def stop = turn("off")

  def start
    web.reload.update!(power_state: "off")
    turn("on")
  end

  def perform_power(run)
    @pressed_at = Time.current
    answer_ssh
    described_class.perform_now(run.id)
    run.reload
  end

  def look_again(to)
    run = PowerRequest.new(instance: web.reload, turn: to).check_again!(actor: operator)
    described_class.perform_now(run.id)
    run.reload
  end

  def ends(run, outcome, words, retry: false, check_again: false)
    expect(run).to have_attributes(state: outcome == "done" ? "succeeded" : "failed", failure_reason: (outcome unless outcome == "done"), summary: words)
    expect(Power.shown(web.reload)).to have_attributes(outcome:, words:, retry?: binding.local_variable_get(:retry), check_again?: check_again)
  end

  describe "a stop" do
    it "asks the guest to shut down, waits until it is off, and records who stopped it" do
      run = stop
      ends(run, "done", "web-1 is off.")
      expect(guest).to have_received(:shutdown_guest).with("web-1").once
      expect(web).to have_attributes(power_state: "off", stopped_here?: true, stopped_at: epoch, stopped_by_label: operator.email, power_seen_at: epoch + 60.seconds)
      expect(lines(run)).to eq([ "Asked web-1 to shut down.", "web-1 is off." ])
      expect(Run.where(job_type: %w[service_check plan])).to be_empty
      travel 11.minutes
      expect(Power.shown(web)).to be_nil # said for 10 minutes, as a reboot's
    end

    it "never cuts the power of a guest that doesn't shut down: it says so, and once it does go off it was stopped here" do
      self.power = ->(_) { "poweredOn" }
      ends(stop, "still_on", "web-1 was asked to stop but is still running after 10 minutes. It may yet stop. Its power is never cut from here.", retry: true)
      expect(guest).to have_received(:shutdown_guest).once
      expect(guest).not_to have_received(:power_on)
      expect(web).to have_attributes(power_state: "on", stopped_here?: false)
      expect(PowerRequest.new(instance: web, turn: "off")).to be_asked_before
      web.update!(power_state: "off") # as a later plan sees it
      expect(web).to be_stopped_here
      expect(Power.shown(web)).to be_nil # nothing left to retry
    end

    it "asks for nothing, and records nothing, while it can't be asked cleanly" do
      { "its VMware Tools isn't running, so it can't be asked to shut down" => -> { self.tools = ->(_) { false } },
        "a backup is running on it" => -> { self.tools = ->(_) { true }; self.backup = "activating" },
        "it is suspended" => -> { self.power = ->(_) { "suspended" } },
        "vSphere has no instance of that name" => -> { self.power = ->(_) { nil } },
        "vSphere didn't answer" => -> { self.power = ->(_) { Integrations::Http::Unreachable.new("no answer") } } }.each do |why, given|
        given.call
        ends(stop, "not_stopped", "web-1 was not stopped: #{why}.", retry: true)
        expect(web).to have_attributes(stopped_at: nil, power_state: "on")
      end
      allow_any_instance_of(Integration).to receive(:credential).and_raise(CredentialBox::Unreadable)
      expect(stop.summary).to eq("web-1 was not stopped: the ESXi host's credential can't be opened: test it in Settings.")
      expect(guest).not_to have_received(:shutdown_guest)
    end

    it "records nothing when the host refused it, and waits when it may have been asked" do
      allow(guest).to receive(:shutdown_guest).and_raise(VsphereGuestinfo::Fault, "no privilege")
      ends(stop, "not_stopped", "web-1 was not stopped: vSphere refused it.", retry: true)
      expect(web.stopped_at).to be_nil
      expect(Power.asked(web)).to be_nil
      allow(guest).to receive(:shutdown_guest).and_return(false)
      expect(stop.summary).to eq("web-1 was not stopped: vSphere has no instance of that name.")
      allow(guest).to receive(:shutdown_guest).and_raise(Integrations::Http::Unreachable, "the answer was lost")
      ends(stop, "done", "web-1 is off.")
    end

    it "goes on without a look over SSH, saying so, and is done at once when it is off already" do
      self.ssh = ->(_) { nil }
      expect(lines(stop).first).to eq("No answer over SSH: going on without knowing whether a backup of its own runs.")
      web.reload.update!(power_state: "on", stopped_at: nil) # as last read
      self.power = ->(_) { "poweredOff" }
      ends(stop, "done", "web-1 is off.")
      expect(guest).to have_received(:shutdown_guest).once
      expect(web).to be_stopped_here
    end

    it "doesn't know when vSphere stops answering, and Check again looks without asking anything" do
      self.power = ->(t) { t < 1 ? "poweredOn" : Integrations::Http::Unreachable.new("no answer") }
      ends(stop, "power_not_known", "web-1 was asked to stop, but the console can't tell whether it did.", check_again: true)
      self.power = ->(_) { "poweredOff" }
      ends(look_again("off"), "done", "web-1 is off.")
      expect(guest).to have_received(:shutdown_guest).once
      expect(web).to be_stopped_here
    end

    it "stops asking vSphere once it refused the sign-in" do
      self.power = ->(t) { t < 1 ? "poweredOn" : VsphereGuestinfo::Refused.new("wrong password") }
      expect(stop.failure_reason).to eq("power_not_known")
      expect(guest).to have_received(:power_state).exactly(3).times
    end

    it "is never taken for more than it was when the worker is killed: before it asked, and after" do
      allow(guest).to receive(:tools_running?).and_raise(worker_killed)
      run = PowerRequest.new(instance: web, turn: "off").submit!(actor: operator)
      killed_power(run)
      expect(Power.shown(web.reload)).to have_attributes(outcome: "not_stopped", retry?: true)
      expect(web.stopped_at).to be_nil

      allow(guest).to receive(:tools_running?).and_return(true)
      allow(guest).to receive(:shutdown_guest).and_raise(worker_killed)
      killed_power(PowerRequest.new(instance: web, turn: "off").submit!(actor: operator))
      expect(Power.shown(web.reload)).to have_attributes(outcome: "power_not_known", check_again?: true, unseen?: true)
      expect(web.stopped_at).to be_present # if it goes down now, it was asked to
    end

    it "does nothing once it waited too long, or when something it waits for has started before it, or its instance is gone" do
      run = PowerRequest.new(instance: web, turn: "off").submit!(actor: operator)
      travel 16.minutes
      expect(perform_power(run).summary).to eq("web-1 was not stopped: it waited too long.")
      late = PowerRequest.new(instance: web, turn: "off").submit!(actor: operator)
      travel 16.minutes
      expect(Runs.recover_interrupted!).to eq(1)
      expect(late.reload).to have_attributes(state: "failed", failure_reason: "not_stopped", summary: "web-1 was not stopped: it waited too long.")

      Run.create!(job_type: "backup_now", state: "running", root: "app", heartbeat_at: Time.current, parameters: { "tenant" => "app", "instance" => "web-1" }, **Run.starter_columns(operator))
      behind = Run.create!(job_type: "power", root: "app", parameters: { "tenant" => "app", "instance" => "web-1", "turn" => "off" }, **Run.starter_columns(operator))
      expect(perform_power(behind).summary).to eq("web-1 was not stopped: the backup is running.")
      web.update!(removed_at: Time.current)
      gone = Run.create!(job_type: "power", root: "app", parameters: { "tenant" => "app", "instance" => "web-1", "turn" => "off" }, **Run.starter_columns(operator))
      expect(perform_power(gone).summary).to eq("web-1 was not stopped: it isn't in app now.")
      expect(guest).not_to have_received(:shutdown_guest)
    end

    it "looks at nothing when nothing was asked, or the host isn't set up any more" do
      run = Run.create!(job_type: "power", root: "app", parameters: { "tenant" => "app", "instance" => "web-1", "turn" => "off", "look_only" => true }, **Run.starter_columns(operator))
      expect(perform_power(run).failure_reason).to eq("not_stopped")
      run = Run.create!(job_type: "power", root: "app", power: { "asked_at" => 1.minute.ago.utc.iso8601(6) }, parameters: { "tenant" => "app", "instance" => "web-1", "turn" => "off", "look_only" => true }, **Run.starter_columns(operator))
      allow_any_instance_of(Integration).to receive(:credential).and_raise(CredentialBox::Unreadable)
      expect(perform_power(run).failure_reason).to eq("power_not_known")
    end
  end

  # The worker killed: nothing of the run's code goes on, and a minute or two later it is found interrupted.
  def killed_power(run)
    expect { perform_power(run) }.to raise_error(worker_killed)
    travel 2.minutes
    Runs.recover_interrupted!
  end

  describe "a start" do
    before do
      self.power = ->(t) { t < 5 ? "poweredOff" : "poweredOn" }
      self.tools = ->(t) { t >= 40 }
      web.update!(stopped_at: 1.hour.ago, stopped_by_label: "jane@example.com")
    end

    it "turns it on, waits for its guest, and then checks its services and reads it again" do
      InstanceService.create!(tenant: "app", name: "web-1", state: "generated", services: { "docker" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
      run = start
      ends(run, "done", "web-1 is running.")
      expect(guest).to have_received(:power_on).with("web-1").once
      expect(web).to have_attributes(power_state: "on", stopped_at: nil, stopped_by_label: nil)
      expect(Run.where(job_type: "service_check").sole).to have_attributes(root: "app", started_by_type: "system")
      expect(Run.where(job_type: "plan").sole.root).to eq("app")
      expect(lines(run)).to eq([ "Asked web-1 to start.", "web-1 is running.", "Its services are checked next, in a run of its own." ])
    end

    it "has the tenant's deploy key added that it waited for while it was off (SSH-KEYS)" do
      key = SshKey.create!(kind: "deploy", tenant: "app", name: "app", public_key:, fingerprint: console_key, everywhere_at: 1.day.ago, main_at: 1.day.ago)
      start
      expect(Run.where(job_type: "ssh_keys").sole).to have_attributes(root: "app", started_by_type: "system")
      expect(key.missing).to eq([ web ])
      allow(Runs).to receive(:put_owed_keys!).and_raise(ActiveRecord::ConnectionTimeoutError)
      self.power = ->(t) { t < 5 ? "poweredOff" : "poweredOn" }
      expect(lines(start)).to include("Couldn't start adding its deploy key (ConnectionTimeoutError): the daily run does.")
    end

    it "says that it is on but doesn't answer, and isn't stopped any more" do
      self.tools = ->(_) { false }
      ends(start, "not_up", "web-1 is on, but isn't answering after 10 minutes. Look at its console in ESXi.", check_again: true)
      expect(web).to have_attributes(power_state: "on", stopped_at: nil)
      self.tools = ->(_) { true }
      ends(look_again("on"), "done", "web-1 is running.")
    end

    it "doesn't know when it isn't seen on, and stays stopped when nothing was asked" do
      self.power = ->(_) { "poweredOff" }
      self.tools = ->(_) { false }
      ends(start, "power_not_known", "web-1 was asked to start, but the console can't tell whether it did.", check_again: true)
      expect(web).to be_stopped_here
      allow(guest).to receive(:power_on).and_raise(VsphereGuestinfo::Fault, "no privilege")
      ends(start, "not_started", "web-1 was not started: vSphere refused it.", retry: true)
      expect(web).to be_stopped_here
    end

    it "is done when it can't start the plan that reads it again, or when it runs already" do
      allow(Runs).to receive(:refresh_plans!).and_raise(ActiveRecord::ConnectionTimeoutError)
      run = start
      expect(run.state).to eq("succeeded")
      expect(lines(run).last).to eq("Couldn't start a plan to read it again (ConnectionTimeoutError): the hourly one does.")
      self.power = ->(_) { "poweredOn" }
      ends(start, "done", "web-1 is running.")
      expect(guest).to have_received(:power_on).once
    end
  end

  describe "the end of a change that found it off" do
    let(:resize) { ChangeRequest.new(root: "app", kind: "resize", title: "Resize web-1", state: "applied", files: [ { "write" => { "name" => "web-1" } } ], target_path: "tf-config/tenants/app/instance_web-1.tf", **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) } }

    def ending = Runs.start_once!("power", tenant: "app", name: "web-1", actor: Audit::SYSTEM, turn: "off", change_request: resize.id)

    # Its run, each time it comes back from being parked, until it ends.
    def again(run = ending)
      perform_power(run)
      while run.parked?
        travel_to(run.parked_until)
        yield passed if block_given?
        answer_ssh
        described_class.perform_now(run.id)
        run.reload
      end
      run
    end

    def backs_up! = InstanceService.create!(tenant: "app", name: "web-1", state: "generated", services: { "postgres" => {}, "backup_agent" => {} }, commit_sha: "a" * 40, synced_at: Time.current)

    def working!(job_type, **attributes)
      Run.create!(job_type:, state: "running", root: "app", heartbeat_at: Time.current, parameters: { "tenant" => "app", "instance" => "web-1" }, **Run.starter_columns(operator), **attributes)
    end

    it "stops it once its guest is up, and leaves how it was stopped as it was" do
      self.tools = ->(t) { t >= 45 }
      self.power = ->(t) { t < 200 ? "poweredOn" : "poweredOff" }
      run = again
      ends(run, "done", "web-1 is off.")
      expect(lines(run)).to eq([ "Waiting for its guest to start.", "Asked web-1 to shut down.", "web-1 is off." ])
      expect(web).to have_attributes(power_state: "off", stopped_at: nil, stopped_here?: false) # it was off some other way

      web.reload.update!(power_state: "on", stopped_at: 1.day.ago, stopped_by_label: "jane@example.com")
      again
      expect(web.reload).to have_attributes(stopped_here?: true, stopped_by_label: "jane@example.com", stopped_at: be < 23.hours.ago)
    end

    it "waits, on no worker thread, for a backup to finish, also one that was due while it was off and starts late" do
      backs_up!
      self.power = ->(t) { t < 2000 ? "poweredOn" : "poweredOff" }
      self.ssh = ->(t) { t < 60 ? nil : [ new_boot, t ] }
      run = again { |t| self.backup = t.between?(200, 1500) ? "activating" : "inactive" }
      ends(run, "done", "web-1 is off.")
      expect(lines(run)).to eq([ "Waiting for it to answer over SSH.", "Waiting for a backup that may start now that it is on.", "Waiting for its backup to finish.", "Asked web-1 to shut down.", "web-1 is off." ])
      expect(guest).to have_received(:shutdown_guest).once
      expect(run.power["asked_at"]).to be > (epoch + 1500.seconds).iso8601
    end

    it "says on its page that it waits, and gives up after two hours, saying why" do
      self.power = ->(_) { "poweredOn" }
      self.backup = "active"
      run = ending
      perform_power(run)
      expect(run).to have_attributes(parked?: true, summary: "Waiting for its backup to finish.")
      expect(Power.shown(web.reload)).to have_attributes(under_way?: true, waits_for_work?: true)
      ends(again(run), "not_stopped", "web-1 was not stopped: a backup was still running on it after 2 hours.", retry: true)
      expect(run.finished_at).to be_between(epoch + 2.hours, epoch + 125.minutes)
      expect(guest).not_to have_received(:shutdown_guest)
    end

    it "waits for the console's own work on it, and for an apply that has its turn, but never for one that may wait for it" do
      self.power = ->(t) { t < 400 ? "poweredOn" : "poweredOff" }
      working!("apply", turn_roots: [ "app" ], parameters: { "change_request" => resize.id }) # its own change's, about to end
      working!("service_apply", parked_until: 1.minute.from_now, parameters: { "tenant" => "app", "instance" => "web-1" })
      backup = working!("backup_now")
      other = working!("apply", turn_roots: [ "app" ], parameters: { "change_request" => 987 })
      run = again do |t|
        backup.update!(state: "succeeded", finished_at: Time.current) if t > 100
        other.update!(state: "succeeded", finished_at: Time.current) if t > 200
      end
      expect(run.state).to eq("succeeded")
      expect(lines(run).first(2)).to eq([ "Waiting for the backup to end.", "Waiting for change #987 to end." ])
      working!("restore")
      self.power = ->(_) { "poweredOn" }
      expect(again.summary).to eq("web-1 was not stopped: the restore was still running after 2 hours.")
    end

    it "goes on without a look over SSH once none was answered for ten minutes, and at once when none can be" do
      self.ssh = ->(_) { nil }
      self.power = ->(t) { t < 700 ? "poweredOn" : "poweredOff" }
      expect(lines(again)).to eq([ "Waiting for it to answer over SSH.", "No answer over SSH: going on without knowing whether a backup of its own runs.", "Asked web-1 to shut down.", "web-1 is off." ])
      Integration.where(provider: "vm_access").delete_all
      self.power = ->(t) { t < 60 ? "poweredOn" : "poweredOff" }
      expect(lines(again).first).to eq("Instance access isn't set up: going on without knowing whether a backup of its own runs.")
    end

    it "tries vSphere again for ten minutes, but not once it refused the sign-in" do
      self.power = ->(t) { t < 100 ? Integrations::Http::Unreachable.new("no answer") : (t < 300 ? "poweredOn" : "poweredOff") }
      expect(again.state).to eq("succeeded")
      self.power = ->(_) { Integrations::Http::Unreachable.new("no answer") }
      expect(again.summary).to eq("web-1 was not stopped: vSphere didn't answer.")
      self.power = ->(_) { VsphereGuestinfo::Refused.new("wrong password") }
      run = ending
      perform_power(run)
      expect(run).to have_attributes(state: "failed", summary: "web-1 was not stopped: vSphere didn't answer.")
    end

    it "finds the instance by its name, whichever tenant undoing a move left it in" do
      new_tenant!("other", root_written: true)
      run = ending
      web.update!(tenant: "other")
      expect(again(run).state).to eq("succeeded")
      expect(web.reload.power_state).to eq("off")
    end

    it "leaves it on when its guest never comes up or the host refuses, never the console's own, and stands for longer than a press" do
      self.power = ->(_) { "poweredOn" }
      self.tools = ->(_) { false }
      expect(again.summary).to eq("web-1 was not stopped: its VMware Tools isn't running, so it can't be asked to shut down.")
      self.tools = ->(_) { true }
      allow(guest).to receive(:shutdown_guest).and_raise(VsphereGuestinfo::Fault, "no")
      web.reload.update!(stopped_at: 1.day.ago)
      expect(again.summary).to eq("web-1 was not stopped: vSphere refused it.")
      expect(web.reload.stopped_at).to be_present
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      expect(again.summary).to eq("web-1 was not stopped: it runs this console.")
      waiting = ending
      travel 1.hour
      expect { Power.expire! }.not_to(change { waiting.reload.state })
      travel 6.hours
      expect { Power.expire! }.to change { waiting.reload.state }.to("failed")
    end

    describe "owed, when it couldn't start" do
      before { Runs.owe_stops!(resize, [ "web-1" ]) }

      def stops = Run.where(job_type: "power").order(:id)

      it "starts within a minute of the apply's end, once, and not while its apply goes on or its power is looked at" do
        apply = working!("apply", parameters: { "change_request" => resize.id })
        RecoverInterruptedRunsJob.perform_now
        expect(stops).to be_empty
        apply.update!(heartbeat_at: 5.minutes.ago) # its worker was killed
        look = Runs.start_once!("power", tenant: "app", name: "web-1", actor: operator, turn: "off", look_only: true)
        RecoverInterruptedRunsJob.perform_now
        expect([ apply.reload.failure_reason, stops.count ]).to eq([ "interrupted", 1 ])
        look.update!(state: "succeeded", finished_at: Time.current)
        2.times { RecoverInterruptedRunsJob.perform_now }
        expect(stops.count).to eq(2)
        expect(stops.last).to have_attributes(root: "app", started_by_type: "system", parameters: include("turn" => "off", "change_request" => resize.id))
        expect(web.reload.stop_owed_for).to be_nil
      end

      it "isn't any more once someone pressed Stop or Start, but still is after a Check again" do
        stops.create!(root: "app", state: "failed", failure_reason: "power_not_known", power: { "asked_at" => Time.current.utc.iso8601(6) }, parameters: { "tenant" => "app", "instance" => "web-1", "turn" => "off" }, **Run.starter_columns(operator))
        PowerRequest.new(instance: web.reload, turn: "off").check_again!(actor: operator)
        expect(web.reload.stop_owed_for).to eq(resize.id)
        stops.update_all(state: "failed", failure_reason: "not_stopped")
        PowerRequest.new(instance: web, turn: "off").submit!(actor: operator)
        expect(web.reload.stop_owed_for).to be_nil
      end
    end
  end
end
