# A rebooting instance's world (INSTANCE-REBOOT), told by the seconds since its reboot's run began: what vSphere says of its
# guest tools and what answers over SSH. Runs::RebootJob's wait moves the clock instead of sleeping, so ten minutes pass at
# once. ssh is a stand-in on the tool path that prints what the world has for now, or exits as ssh does unanswered.
RSpec.shared_context "a rebooting instance" do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:old_boot) { "11111111-1111-4111-8111-111111111111" }
  let(:new_boot) { "22222222-2222-4222-8222-222222222222" }
  let(:epoch) { Time.zone.local(2026, 12, 22, 12) }
  let(:vsphere_password) { "vsphere-#{'p' * 20}" }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:guest) { instance_double(VsphereGuestinfo, power_state: "poweredOn", reboot: true) }
  let!(:tenant) { new_tenant!("app", posture: "public", root_written: true, interface_identifier: "opt8") }
  let!(:web) { rebootable!("web-1") }

  # Each a lambda of the seconds passed. tools: true, false, or an exception to raise. ssh: [ boot id, uptime ] or nil.
  attr_accessor :tools, :ssh, :backup

  def rebootable!(name, tenant: "app", **attributes)
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", dns_name: "#{name}.example.net", observed_at: Time.current, **attributes)
  end

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def vsphere! = save("vsphere", { server: "esxi.lan", user: "svc-console" }, vsphere_password)

  def access! = save("vm_access", { user: "engineer" }, ssh_key)

  def passed = Time.current - (@pressed_at || epoch)

  def ssh_calls = fake.join("ssh-calls").file? ? fake.join("ssh-calls").read.lines(chomp: true).map { _1.split("\t") } : []

  def lines(run) = run.log_lines.reorder(:position).pluck(:text)

  def answer_ssh
    boot_id, uptime = ssh.call(passed)
    return FileUtils.rm_f(fake.join("look")) unless boot_id

    fake.join("look").write("#{boot_id}\n#{uptime} 99.10\n#{[ "inactive", backup || "inactive", "inactive" ].join("\n\n")}\n")
  end

  # Down from second 10 to 58 and then up again, as a clean restart goes.
  def restarts(down: 10, up: 58)
    self.tools = ->(t) { t < down || t >= up }
    self.ssh = ->(t) { t < down ? [ old_boot, 90_000 + t ] : ([ new_boot, t - up + 5 ] if t >= up) }
  end

  def press(instance = web) = RebootRequest.new(instance: instance.reload).submit!(actor: operator)

  # looking: a Check again, whose instance goes on from where it was.
  def perform(run, looking: false)
    @pressed_at = Time.current unless looking
    answer_ssh
    Runs::RebootJob.perform_now(run.id)
    run.reload
  end

  def reboot(instance = web) = perform(press(instance))

  def check_again(instance = web) = perform(RebootRequest.new(instance:).check_again!(actor: operator), looking: true)

  # The worker killed: nothing of the run's code goes on, and a minute or two later it is found interrupted.
  def killed(run)
    expect { perform(run) }.to raise_error(worker_killed)
    travel 2.minutes
    Runs.recover_interrupted!
    run.reload
  end

  let(:worker_killed) { Class.new(Exception) } # rubocop:disable Lint/InheritException -- a kill is no StandardError

  before do
    travel_to(epoch)
    restarts
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
    allow(guest).to receive(:tools_running?) { tools.call(passed).then { _1.is_a?(Exception) ? raise(_1) : _1 } }
    stub_const("Runs::AnsibleWork::KNOWN_HOSTS", -> { fake.join("ssh/known_hosts") })
    fake.join("ssh-tool").mkpath
    fake.join("ssh-tool/ssh").write(<<~SH)
      #!/bin/sh
      printf '%s\t' "$@" >> "#{fake}/ssh-calls"; echo >> "#{fake}/ssh-calls"
      [ -f "#{fake}/look" ] || { echo "ssh: connect to host web-1.example.net port 22: No route to host" >&2; exit 255; }
      cat "#{fake}/look"
    SH
    fake.join("ssh-tool/ssh").chmod(0o755)
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}/ssh-tool:#{fake}:/usr/local/bin:/usr/bin:/bin"))
    allow_any_instance_of(Runs::RebootJob).to receive(:pause) do |_job, seconds|
      travel(passed < 100 ? seconds : 25) # every look of the first minutes, then fewer
      answer_ssh
    end
  end

  after { FileUtils.rm_rf(fake) }
end
