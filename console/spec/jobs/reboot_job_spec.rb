require "rails_helper"

# Rebooting an instance (INSTANCE-REBOOT, FR-2.5), against stand-ins for ssh and vSphere (support/reboots.rb): what "back"
# means, every way a reboot ends, and the worker killed at each step. No instance is reached.
RSpec.describe Runs::RebootJob do
  include_context "a rebooting instance"

  before do
    vsphere!
    access!
  end

  def services! = InstanceService.create!(tenant: "app", name: "web-1", state: "generated", services: { "docker" => {} }, commit_sha: "a" * 40, synced_at: Time.current)

  # The page's words and button for how it ended.
  def ends(run, outcome, words, retry: false, check_again: false)
    expect(run).to have_attributes(state: outcome == "back" ? "succeeded" : "failed", failure_reason: (outcome unless outcome == "back"), summary: words)
    expect_shown(outcome, words, retry:, check_again:)
  end

  def expect_shown(outcome, words, retry: false, check_again: false)
    expect(Reboot.shown(web.reload)).to have_attributes(outcome:, words:, retry?: binding.local_variable_get(:retry), check_again?: check_again)
  end

  describe "back" do
    it "is said when the tools run, SSH answers and the boot id is another, with how long it was away; its services are checked next" do
      services!
      run = reboot
      ends(run, "back", "web-1 is back. It was away for 55 seconds.") # answered last at 5 seconds, then at 60: within a look of the 48 it was
      expect(guest).to have_received(:reboot).with("web-1").once
      expect(run.reboot).to include("boot_id" => old_boot, "asked_at" => epoch.utc.iso8601(6), "checked" => true)
      expect(Run.where(job_type: "service_check").sole).to have_attributes(root: "app", parameters: include("instance" => "web-1"), started_by_type: "system", state: "queued")
      expect(lines(run)).to eq([ "Asked web-1 to restart.", "web-1 stopped.", "web-1 is back. It was away for 55 seconds.", "Its services are checked next, in a run of its own." ])
    end

    it "signs in as Ansible does, with one fixed command and a connection of its own, and keeps the key and password out of the log" do
      run = reboot
      expect(ssh_calls.first).to eq([ "-F", "/dev/null", "-T", "-p", "22", "-i", ssh_calls.first[6], "-l", "engineer", "-o", "UserKnownHostsFile=#{fake}/ssh/known_hosts", "-o", "StrictHostKeyChecking=accept-new",
                                  "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "ControlPath=none", "-o", "ConnectTimeout=3", "-o", "ServerAliveInterval=2", "-o", "ServerAliveCountMax=2",
                                  "--", "web-1.example.net", described_class::BACKUPS ])
      expect(ssh_calls.drop(1).map(&:last).uniq).to eq([ described_class::BOOT ])
      expect(File.exist?(ssh_calls.first[6])).to be(false) # the key went with the run
      expect(lines(run).join).not_to match(/#{vsphere_password}|b3BlbnN|\$ ssh/)
    end

    it "is never said while the boot id is the old one, whatever the tools did" do
      self.tools = ->(t) { !t.between?(10, 60) }
      self.ssh = ->(t) { [ old_boot, 3 ] } # even with an uptime that looks new
      ends(reboot, "still_running", "web-1 was asked to reboot but is still running. It may yet restart.", retry: true)
    end

    it "waits for the tools when SSH answers first, and for SSH when the tools run first" do
      self.tools = ->(t) { t < 10 || t >= 200 }
      expect(reboot.summary).to eq("web-1 is back. It was away for 55 seconds.") # SSH's times
      expect(passed).to eq(200)
      travel_to(epoch)
      Run.where(job_type: "reboot").delete_all
      self.tools = ->(t) { t < 10 || t >= 20 }
      expect(reboot.summary).to eq("web-1 is back. It was away for 55 seconds.")
      expect(passed).to eq(60)
    end

    it "goes by the uptime when no boot id was saved: less than the time since it asked" do
      self.ssh = ->(t) { [ new_boot, t - 58 + 5 ] if t >= 58 } # no answer before: that may be why
      run = reboot
      expect(run.reboot).not_to have_key("boot_id")
      ends(run, "back", "web-1 is back.") # no answer before, so how long isn't known
      expect(lines(run).first).to eq("No answer over SSH: going on without knowing whether a backup of its own runs.")

      travel_to(epoch)
      Run.where(job_type: "reboot").delete_all
      self.ssh = ->(t) { [ old_boot, 90_000 + t ] if t >= 58 }
      ends(reboot, "still_running", "web-1 was asked to reboot but is still running. It may yet restart.", retry: true)
    end

    it "takes an answer that isn't a boot id and an uptime for none" do
      [ "Your account has expired", "caf\xE9" ].each do |said| # the second isn't UTF-8
        self.ssh = ->(_) { [ said, "" ] }
        travel_to(epoch)
        ends(reboot, "not_known", "web-1 is running. The console can't tell whether it restarted.")
      end
    end

    it "stays back when its services check can't start, and says so" do
      services!
      allow(Runs).to receive(:check_services!).and_raise(ActiveRecord::ConnectionTimeoutError)
      run = reboot
      expect(run).to have_attributes(state: "succeeded")
      expect(lines(run).last).to eq("Couldn't start the check of its services (ConnectionTimeoutError): Check now on its Services tab does.")
      expect(Reboot.shown(web)).to have_attributes(outcome: "back", unchecked?: true)
    end

    it "is shown for 10 minutes; a failure stays" do
      reboot
      travel 9.minutes
      expect(Reboot.shown(web)&.outcome).to eq("back")
      travel 2.minutes
      expect(Reboot.shown(web)).to be_nil
      self.tools = ->(_) { false }
      reboot
      travel 3.days
      expect(Reboot.shown(web)).to have_attributes(outcome: "not_rebooted")
    end
  end

  describe "when it doesn't end with back" do
    def not_rebooted(why)
      ends(reboot, "not_rebooted", "web-1 was not rebooted: #{why}.", retry: true)
      expect(guest).not_to have_received(:reboot)
      expect(Reboot.asked(web)).to be_nil
    end

    it "was not rebooted without its guest tools" do
      self.tools = ->(_) { false }
      not_rebooted("its VMware Tools isn't running")
    end

    it "was not rebooted while off or suspended, read live, or gone from vSphere" do
      { "poweredOff" => "it is powered off", "suspended" => "it is suspended", nil => "vSphere has no instance of that name" }.each do |state, why|
        allow(guest).to receive(:power_state).and_return(state)
        not_rebooted(why)
      end
    end

    it "was not rebooted while its own timer's backup runs, which only SSH shows" do
      %w[active activating].each do |state|
        self.backup = state
        not_rebooted("a backup is running on it")
      end
    end

    it "was not rebooted when vSphere doesn't answer, or its credential can't be opened" do
      allow(guest).to receive(:power_state).and_raise(Integrations::Http::Unreachable, "esxi.lan didn't answer #{vsphere_password}")
      not_rebooted("vSphere didn't answer")
      expect(lines(Run.last)).to eq([ "vSphere: esxi.lan didn't answer [vsphere_password]", "Failed: web-1 was not rebooted: vSphere didn't answer." ])
      allow_any_instance_of(Integration).to receive(:credential).and_raise(CredentialBox::Unreadable)
      not_rebooted("the vSphere credential can't be opened: test it in Settings")
    end

    it "was not rebooted when the host refused the restart, which asked for nothing" do
      [ VsphereGuestinfo::Fault.new("the host answered HTTP 500: Permission to perform this operation was denied."), VsphereGuestinfo::Refused.new("no") ].each do |error|
        allow(guest).to receive(:reboot).and_raise(error)
        ends(reboot, "not_rebooted", "web-1 was not rebooted: vSphere refused it.", retry: true)
        expect(Reboot.asked(web)).to be_nil
      end
      allow(guest).to receive(:reboot).and_return(false)
      ends(reboot, "not_rebooted", "web-1 was not rebooted: vSphere has no instance of that name.", retry: true)
    end

    it "waits all the same when the answer to the request was lost: it may have been asked" do
      allow(guest).to receive(:reboot).and_raise(Integrations::Http::Unreachable, "timed out")
      ends(reboot, "back", "web-1 is back. It was away for 55 seconds.")
    end

    it "is still running when SSH shows the same boot after 10 minutes" do
      self.tools = ->(_) { true }
      self.ssh = ->(t) { [ old_boot, 90_000 + t ] }
      ends(reboot, "still_running", "web-1 was asked to reboot but is still running. It may yet restart.", retry: true)
      expect(passed).to eq(600)
      expect(RebootRequest.new(instance: web)).to be_asked_before
    end

    it "can't tell whether it restarted when only its tools stopped and ran again: at once without Instance access, after 10 minutes with it" do
      self.ssh = ->(_) { nil }
      ends(reboot, "not_known", "web-1 is running. The console can't tell whether it restarted.")
      expect(passed).to eq(600)
      Integration.for("vm_access").destroy!
      travel_to(epoch)
      run = reboot
      ends(run, "not_known", "web-1 is running. The console can't tell whether it restarted.")
      expect(passed).to eq(60)
      expect(lines(run).first).to eq("Instance access isn't set up: going on without knowing whether a backup of its own runs.")
    end

    # The same rule as every Ansible run's (Runs::AnsibleWork#pin_renamed!).
    it "doesn't sign in while a change of its DNS name is unfinished, and takes only the pinned key after one" do
      renamed = ChangeRequest.new(root: "app", title: "Change web-1's DNS name", kind: "rename", renamed_from: "web-1", state: "rejected", target_path: Generated::Writer.path_for("app", "web-1"),
                                  rename_facts: { "dns" => [ "old.example.net", "web-1.example.net" ] }, files: [ { "write" => { "name" => "web-1" } } ], **ChangeRequest.requested_by(Audit::SYSTEM))
      renamed.save!(validate: false) # merged by hand on GitHub, which the console hasn't seen
      run = reboot
      ends(run, "not_known", "web-1 is running. The console can't tell whether it restarted.")
      expect(lines(run).first).to eq("Its DNS name is being changed (change ##{renamed.id}), so the console doesn't sign in to it: going on without knowing whether a backup of its own runs.")
      expect(ssh_calls).to be_empty

      renamed.update_columns(state: "applied", rename_step: "done", merge_sha: "d" * 40, merged_at: Time.current)
      travel_to(epoch)
      Run.where(job_type: "reboot").delete_all
      expect(reboot.summary).to start_with("web-1 is back.")
      expect(ssh_calls.flatten.grep(/StrictHostKeyChecking/).uniq).to eq([ "StrictHostKeyChecking=yes" ])
    end

    it "says when the Instance access key can't be opened, and that a backup wasn't looked for" do
      [ CredentialBox::Unreadable, CredentialBox::NoKey ].each do |error|
        travel_to(epoch)
        allow_any_instance_of(Integration).to receive(:credential).and_wrap_original { |original| original.receiver.provider == "vm_access" ? raise(error) : original.call }
        run = reboot
        ends(run, "not_known", "web-1 is running. The console can't tell whether it restarted.")
        expect(lines(run).first).to eq("The Instance access key can't be opened by this worker (test it in Settings, Integrations): going on without knowing whether a backup of its own runs.")
        expect(ssh_calls).to be_empty
      end
    end

    it "was not rebooted when it waited longer than 15 minutes, however it was held" do
      run = press
      travel 15.minutes + 1.second
      ends(perform(run), "not_rebooted", "web-1 was not rebooted: it waited too long.", retry: true)
      expect(guest).not_to have_received(:reboot)
      expect(ssh_calls).to be_empty
      run = press
      travel 14.minutes
      expect(perform(run).state).to eq("succeeded")
    end

    it "restarted but can't be signed in to when SSH showed the new boot and then stopped answering" do
      self.tools = ->(t) { t < 10 || t > 590 || Integrations::Http::Unreachable.new("no") }
      self.ssh = ->(t) { [ new_boot, t - 58 ] if t.between?(60, 300) }
      ends(reboot, "no_sign_in", "web-1 restarted, but the console can't sign in to it.", check_again: true)
    end

    it "is running, and whether it restarted isn't known, when its tools were never seen to stop and SSH never answered" do
      self.tools = ->(_) { true }
      self.ssh = ->(_) { nil }
      ends(reboot, "not_known", "web-1 is running. The console can't tell whether it restarted.")
    end

    it "isn't back when it went down and stays down for 10 minutes" do
      restarts(up: 5000)
      ends(reboot, "not_back", "web-1 isn't back after 10 minutes. Look at its console in ESXi.", check_again: true)
    end

    it "can't tell whether it's back when vSphere stopped answering after it asked, and never signs in again once refused" do
      self.tools = ->(t) { t < 10 || Integrations::Http::Unreachable.new("no route") }
      ends(reboot, "lost", "web-1 was asked to reboot, but the console can't tell whether it's back.", check_again: true)
      expect(lines(Run.last).count("vSphere: no route")).to eq(1)

      travel_to(epoch)
      asked = 0
      self.tools = ->(t) { t.zero? && asked.zero? ? (asked += 1) && true : (asked += 1) && VsphereGuestinfo::Refused.new("locked") }
      expect(reboot.failure_reason).to eq("lost")
      expect(asked).to eq(2)
    end

    it "stops quietly when its run was ended elsewhere, and is interrupted when the worker stops its look" do
      run = press
      allow(guest).to receive(:reboot) { Run.where(id: run.id).update_all(state: "failed", failure_reason: "interrupted") && true }
      perform(run)
      expect(run).to have_attributes(state: "failed", failure_reason: "interrupted", summary: nil)
      allow(guest).to receive(:reboot).and_return(true)
      allow_any_instance_of(Runs::Command).to receive(:run).and_raise(Runs::Failure.new("interrupted", "the worker stopped ssh"))
      expect(reboot).to have_attributes(failure_reason: "interrupted")
      allow_any_instance_of(Runs::Command).to receive(:run).and_raise(Runs::Failure.new("error", "ssh ran longer than 20 seconds and was stopped"))
      expect(reboot).to have_attributes(failure_reason: "not_known") # an answer that never ends is none
    end

    it "gives vSphere a beat that ends it once the run was ended" do
      reboot
      beat = nil
      expect(VsphereGuestinfo).to have_received(:new) { |**options| beat = options.fetch(:beat) }
      expect { beat.call }.to raise_error(Runs::Ended)
    end
  end

  describe "the worker killed" do
    before { services! }

    def lost = [ "lost", "web-1 was asked to reboot, but the console can't tell whether it's back." ]

    it "during 1 or 2: was not rebooted" do
      allow(guest).to receive(:power_state).and_raise(worker_killed)
      killed(press)
      expect_shown("not_rebooted", "web-1 was not rebooted.", retry: true)

      allow(guest).to receive(:power_state).and_return("poweredOn")
      allow_any_instance_of(Runs::Command).to receive(:run).and_raise(worker_killed)
      run = killed(press)
      expect(run).to have_attributes(state: "failed", failure_reason: "interrupted")
      expect_shown("not_rebooted", "web-1 was not rebooted.", retry: true)
      expect(guest).not_to have_received(:reboot)
      expect(RebootRequest.new(instance: web).check_again!(actor: operator)).to be_nil # nothing was ever asked
    end

    it "during 3, after saving and before asking: can't tell; Check again then finds the same boot" do
      self.tools = ->(_) { true }
      self.ssh = ->(t) { [ old_boot, 90_000 + t ] }
      allow(guest).to receive(:reboot).and_raise(worker_killed)
      killed(press)
      expect_shown(*lost, check_again: true)
      expect(check_again.summary).to eq("web-1 was asked to reboot but is still running. It may yet restart.")
      expect_shown("still_running", "web-1 was asked to reboot but is still running. It may yet restart.", retry: true)
      expect(guest).to have_received(:reboot).once # the killed one's
    end

    it "during 3, after asking, or 4: can't tell; Check again then finds it back, and has its services checked" do
      pauses = 0
      allow_any_instance_of(described_class).to receive(:pause) do |_job, seconds|
        raise worker_killed if (pauses += 1) == 1

        travel seconds
        answer_ssh
      end
      killed(press)
      expect_shown(*lost, check_again: true)
      expect(check_again).to have_attributes(state: "succeeded", summary: "web-1 is back.")
      expect_shown("back", "web-1 is back.")
      expect(Run.where(job_type: "service_check").count).to eq(1)
      expect(guest).to have_received(:reboot).once
    end

    it "during 5: is back, and its services check may not have started" do
      allow(Runs).to receive(:check_services!).and_raise(worker_killed)
      run = killed(press)
      expect(run).to have_attributes(state: "failed", failure_reason: "interrupted")
      expect_shown("back", "web-1 is back. It was away for 55 seconds.")
      expect(Reboot.shown(web)).to be_unchecked
    end

    it "during Check again: can't tell still, and it can be pressed again" do
      restarts(up: 5000)
      reboot
      run = RebootRequest.new(instance: web).check_again!(actor: operator)
      allow(guest).to receive(:tools_running?).and_raise(worker_killed)
      killed(run)
      expect_shown(*lost, check_again: true)
    end
  end

  describe "Check again" do
    it "never restarts anything, whatever it finds, and keeps what the reboot had seen" do
      restarts(up: 700)
      reboot
      expect_shown("not_back", "web-1 isn't back after 10 minutes. Look at its console in ESXi.", check_again: true)
      expect(guest).to have_received(:reboot).once

      run = check_again # 100 seconds later it answers
      expect(run.parameters).to include("look_only" => true)
      ends(run, "back", "web-1 is back.")
      expect(ssh_calls.last(5).map(&:last)).to all(eq(described_class::BOOT)) # no look for backups either
      expect(guest).to have_received(:reboot).once
    end

    it "keeps that the reboot before saw the new boot, when only the tools answer now" do
      self.tools = ->(t) { t < 10 }
      self.ssh = ->(t) { [ new_boot, t - 58 ] if t.between?(60, 300) }
      ends(reboot, "not_back", "web-1 isn't back after 10 minutes. Look at its console in ESXi.", check_again: true)
      self.tools = ->(_) { true }
      ends(check_again, "no_sign_in", "web-1 restarted, but the console can't sign in to it.", check_again: true)
      expect(guest).to have_received(:reboot).once
    end

    it "isn't a run about nothing asked: was not rebooted, or, with no vSphere now, can't tell" do
      run = Runs.start!(job_type: "reboot", parameters: { tenant: "app", instance: "web-1", look_only: true }, actor: operator)
      ends(perform(run), "not_rebooted", "web-1 was not rebooted.", retry: true)
      restarts(up: 5000)
      travel_to(epoch)
      reboot
      Integration.for("vsphere").destroy!
      ends(check_again, "lost", "web-1 was asked to reboot, but the console can't tell whether it's back.", check_again: true)
      expect(guest).to have_received(:reboot).once
    end

    it "is one at a time with a reboot" do
      restarts(up: 5000)
      reboot
      expect(RebootRequest.new(instance: web).check_again!(actor: operator)).to be_present
      expect(RebootRequest.new(instance: web).check_again!(actor: operator)).to be_nil
      expect(press).to be_nil
    end
  end

  it "refuses the console's own instance on the worker too, with nothing asked" do
    vm = Rails.configuration.x.console[:console_vm]
    console = rebootable!(vm[:name], tenant: vm[:tenant])
    run = Runs.start!(job_type: "reboot", parameters: { tenant: vm[:tenant], instance: vm[:name] }, actor: operator)
    expect(perform(run)).to have_attributes(state: "failed", failure_reason: "not_rebooted", summary: "#{console.name} was not rebooted: it runs this console.")
    expect(guest).not_to have_received(:reboot)
  end

  it "refuses an instance that went while it waited" do
    run = press
    web.update!(removed_at: Time.current)
    expect(perform(run).summary).to eq("web-1 was not rebooted: it isn't in app now.")
  end

  it "shows nothing of an earlier instance of the name, or from before its rebuild" do
    web.update!(address: "module.web-1")
    self.tools = ->(_) { false }
    reboot
    ChangeRequest.create!(id: 9_001, root: "app", kind: "rebuild", title: "Rebuild web-1", state: "applied", merge_sha: "c" * 40, merged_at: 1.minute.from_now, **ChangeRequest.requested_by(operator),
                          files: [ { "write" => { "name" => "web-1", "rebuild" => "9001", "image_ovf" => "/rails/storage/images/a/a.ova", "num_cpus" => 1, "memory_mb" => 1024, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "network" => "tenant" } } ])
    expect(Reboot.shown(web)).to be_nil
  end

  it "leaves who asked and how it ended in the audit log" do
    run = reboot
    expect(AuditEvent.where(action: "instance.reboot_requested").sole).to have_attributes(actor_label: operator.email, target_label: "web-1 in app", changeset: { "run" => run.id })
    restarts(up: 5000)
    travel_to(epoch)
    failed = reboot
    expect(AuditEvent.where(target_type: "Run", target_id: failed.id).order(:id).pluck(:action, :changeset).last).to eq([ "run.finished", { "state" => %w[running failed], "reason" => "not_back" } ])
  end

  it "takes the instance's place among its Ansible runs, by its key" do
    run = press
    expect(described_class.new(run.id).concurrency_key).to end_with("ansible:web-1")
    expect(described_class.new(run.id).concurrency_limit).to eq(1)
    expect(described_class.parameter_schema.names).to eq(%w[tenant instance look_only])
  end
end
