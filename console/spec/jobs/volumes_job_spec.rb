require "rails_helper"

# The volumes step (VOLUME-DISKS part 2, ADR 0017) against stand-ins for git, ansible-inventory and ansible-playbook. No
# VM is reached. A tenant of the spec's own.
RSpec.describe Runs::VolumesJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:vsphere_password) { "vsphere-#{'p' * 20}" }
  let(:guest) { instance_double(VsphereGuestinfo, ipv4: "10.27.192.3") }
  let(:host) { "web-vm.example.net" }

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def lines(run) = run.log_lines.pluck(:text)

  def answer(recap) = fake.join("out").write("PLAY RECAP ****\n#{host} : #{recap}\n")

  def mount
    run = Runs.mount_volumes!(tenant: "web", name: "web", actor: operator)
    described_class.perform_now(run.id)
    run.reload
  end

  before do
    Tenant.new_tenant(name: "web", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", root_written: true).save!
    infrastructure_app!("hostilecity/op-works", actor: operator)
    save("vm_access", { user: "engineer" }, ssh_key)
    save("vsphere", { server: "esxi.lan", user: "svc-console" }, vsphere_password)
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
    hostvars = { host => { "instance_tenant" => "web", "instance_name" => "web", "instance_volumes" => [ { "name" => "data", "unit" => 1 } ] } }
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => hostvars } }.to_json)
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..] }.to_json) }' -- "$(basename "$0")" "$@")
    { "git" => <<~SH, "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => %(cat "#{fake}/out") }.each do |tool, body|
      case "$1" in
        clone) mkdir -p "$8/ansible" ;;
        rev-parse) echo "#{'a' * 40}" ;;
      esac
    SH
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    stub_const("#{described_class}::WORKSPACES", -> { workspaces.join("runs") })
    stub_const("#{described_class}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  it "plays volumes.yml on the instance alone, from main, and says what it did" do
    answer("ok=3 changed=1 unreachable=0 failed=0")
    run = mount
    expect(run).to have_attributes(state: "succeeded", commit_sha: "a" * 40, summary: "web's volumes are mounted, from aaaaaaa: 1 tasks changed.")
    expect(calls.last["args"]).to include("volumes.yml", "--limit", host)
    expect(calls.last["args"]).not_to include("--check")
  end

  # A Grow that left its instance off marked its filesystem as not grown (owner, 2026-12-21): this step grows it. Only a
  # volume this run mounted, by its path (review of #358).
  # A new instance's volumes are checked before its first install (Runs::ApplyJob), when its name may not be known yet.
  describe "a new instance" do
    let(:write) do
      { "name" => "web", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net",
        "image_ovf" => "/rails/storage/images/d.ova", "disk_label" => "disk0" }
    end
    let!(:created) do
      ChangeRequest.create!(root: "web", title: "Request web", kind: "request", state: "applied", merged_at: 5.minutes.ago, files: [ { "write" => write } ], **ChangeRequest.requested_by(operator))
    end

    before { answer("ok=3 changed=1 unreachable=0 failed=0") }

    it "is reached at the address its guest tools report" do
      expect(lines(mount)).to include("Connecting to #{host} at 10.27.192.3, the address its guest tools report.")
      allow(guest).to receive(:ipv4).and_return("10.27.192.200")
      expect(lines(mount)).to include(a_string_including("not one in tenant web's 10.27.192.0/28: its volumes weren't checked"))
    end

    it "goes by name once it isn't new, or when the inventory has another name for it" do
      created.update!(files: [ { "write" => write.merge("dns_name" => "shop") } ])
      expect(mount.state).to eq("succeeded")
      created.update!(files: [ { "write" => write } ], merged_at: 3.hours.ago)
      expect(mount.state).to eq("succeeded")
      expect(guest).not_to have_received(:ipv4)
    end
  end

  it "clears the mark of each Grow of a volume attached to the instance now, once it succeeds, and no other" do
    ungrown = lambda do |instance, path, attached_to: instance, root: "web"|
      Volume.create!(tenant: "web", address: "vsphere_virtual_disk.#{File.basename(path, '.vmdk')}", path:, name: File.basename(path, ".vmdk"), instance_name: attached_to, observed_at: Time.current) unless attached_to == :gone
      change = ChangeRequest.new(root:, title: "Grow a volume", kind: "volume_grow", state: "applied", volume_path: path, target_path: "tf-config/tenants/web/instance_#{instance}.tf",
                                 filesystem_ungrown_at: Time.current, files: [], **ChangeRequest.requested_by(operator))
      change.save!(validate: false)
      change
    end
    own = ungrown.("web", "volumes/web/data.vmdk")
    moved = ungrown.("old", "volumes/old/logs.vmdk", attached_to: "web") # attached to web since
    renamed = ungrown.("web", "volumes/web/cache.vmdk", root: "legacy/web") # its tenant moved or renamed since its Grow
    elsewhere = ungrown.("web", "volumes/web/media.vmdk", attached_to: "api") # attached elsewhere since
    retired = ungrown.("web", "volumes/web/old.vmdk", attached_to: nil) # kept by a retire of web
    deleted = ungrown.("web", "volumes/web/tmp.vmdk", attached_to: :gone)
    answer("ok=1 changed=0 unreachable=0 failed=1")
    mount
    expect(own.reload.filesystem_ungrown_at).to be_present # a failure leaves Disks' Grow filesystem
    answer("ok=3 changed=1 unreachable=0 failed=0")
    run = mount
    expect([ own, moved, renamed ].map { _1.reload.filesystem_ungrown_at }).to eq([ nil, nil, nil ])
    expect([ elsewhere, retired, deleted ].map { _1.reload.filesystem_ungrown_at }).to all(be_present)
    expect(lines(run)).to include("Filesystem grown on volumes/web/data.vmdk, volumes/old/logs.vmdk, and volumes/web/cache.vmdk, as a Grow that found its instance off left it: " \
                                  "Disks no longer says it isn't.")
    expect(lines(mount).grep(/Filesystem grown/)).to be_empty
  end

  it "fails, saying so, when the play doesn't finish" do
    answer("ok=1 changed=0 unreachable=0 failed=1")
    run = mount
    expect(run).to have_attributes(state: "failed", failure_reason: "exit_status", summary: "web's volumes aren't all mounted: 0 unreachable, 1 failed. Read the log, then try again.")
    fake.join("out").write("")
    expect(mount.summary).to eq("web's volumes aren't all mounted. Read the log, then try again.")
  end

  describe "after a rebuild (VOLUME-REBUILD)" do
    let(:values) do
      { "name" => "web", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
        "image_ovf" => "/rails/storage/images/debian13.ova", "disk_uuid" => true }
    end

    def rebuild!(services_plan_hash: "f" * 64)
      id = next_change_id
      ChangeRequest.create!(id:, root: "web", title: "Rebuild web", kind: "rebuild", state: "applied", files: [ { "write" => values.merge("rebuild" => id.to_s) } ],
                            services_plan_hash:, **ChangeRequest.requested_by(operator))
    end

    def mount_after(change)
      run = Runs.mount_volumes!(tenant: "web", name: "web", actor: operator, change:)
      described_class.perform_now(run.id)
      run.reload
    end

    it "installs the instance's services again only once its volumes are mounted" do
      change = rebuild!
      answer("ok=1 changed=0 unreachable=0 failed=1")
      expect(mount_after(change).state).to eq("failed")
      expect(Run.where(job_type: "service_install")).to be_empty
      answer("ok=3 changed=0 unreachable=0 failed=0")
      run = mount_after(change)
      expect(run.parameters).to eq("tenant" => "web", "instance" => "web", "change_request" => change.id)
      expect(Run.find_by!(job_type: "service_install").parameters).to eq("tenant" => "web", "change_request" => change.id)
      expect(lines(run)).to include("Installing web's services again with Ansible, in a run of its own.")
    end

    it "installs nothing for a rebuild without services, and logs an install it couldn't start" do
      answer("ok=3 changed=0 unreachable=0 failed=0")
      expect(mount_after(rebuild!(services_plan_hash: nil)).state).to eq("succeeded")
      expect(Run.where(job_type: "service_install")).to be_empty
      allow(Runs).to receive(:install_services!).and_raise(ActiveRecord::ConnectionTimeoutError)
      run = mount_after(rebuild!)
      expect(run.state).to eq("succeeded")
      expect(lines(run)).to include("Couldn't start the install of web's services (ConnectionTimeoutError); Retry on its Services tab starts it.")
    end

    # SSH host keys (owner, 2026-12-21; review of #359): only a rebuild's own volumes run, while its apply's mark is set,
    # connects to the address the new VM's guest tools report and pins its key in a file of the run's own; the shared
    # file's line is replaced, and the mark cleared, only once that run finished. Real ssh-keygen. The stand-in playbook
    # acts as ssh with accept-new on the known_hosts file its SSH arguments name: no line for the host, it pins the key
    # the instance offers (offered); the same line, it connects; another key, it is unreachable.
    describe "the new VM's host key" do
      let(:known) { workspaces.join("known_hosts") }
      let(:keys) { Pathname(Dir.mktmpdir) }

      let(:old_key) { key("old") }
      let(:other_key) { key("other") }
      let(:new_key) { key("new") }

      def key(name)
        system("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "", "-f", keys.join(name).to_s, exception: true)
        keys.join("#{name}.pub").read.split.first(2).join(" ")
      end

      def fingerprint(name) = IO.popen([ "ssh-keygen", "-l", "-f", keys.join("#{name}.pub").to_s ], &:read).split[1]

      def offer(public_key) = fake.join("offered").write("#{host} #{public_key}\n")

      def connection = JSON.parse(fake.join("connection.json").read)

      before do
        known.write("#{host} #{old_key}\nother-vm.example.net #{other_key}\n")
        fake.join("ansible-playbook").write(<<~SH)
          #!/bin/sh
          file=$(echo "$ANSIBLE_SSH_ARGS" | sed -n 's/.*UserKnownHostsFile=\\([^ ]*\\).*/\\1/p')
          echo "$file" > "#{fake}/known_used"
          for arg; do case "$arg" in @*) cp "${arg#@}" "#{fake}/connection.json" ;; esac; done
          offered=$(cat "#{fake}/offered")
          pinned=$(grep "^#{host} " "$file" || true)
          if [ -z "$pinned" ]; then echo "$offered" >> "$file"; pinned="$offered"; fi
          if [ "$pinned" != "$offered" ]; then echo "PLAY RECAP ****"; echo "#{host} : ok=0 changed=0 unreachable=1 failed=0"; exit 4; fi
          cat "#{fake}/out"
        SH
        offer(new_key)
        answer("ok=3 changed=0 unreachable=0 failed=0")
      end

      after { FileUtils.rm_rf(keys) }

      it "pins the new key at the address the guest tools report, in the run's own file, and only then replaces the shared line and clears the mark" do
        change = rebuild!
        change.update_columns(host_key_retrust_at: Time.current)
        allow(guest).to receive(:ipv4).and_return(nil, "10.27.192.3") # its guest tools report it a moment after boot
        allow_any_instance_of(described_class).to receive(:sleep) # rubocop:disable RSpec/AnyInstance
        run = mount_after(change)
        expect(run.state).to eq("succeeded")
        expect(fake.join("known_used").read.strip).to end_with("ssh/first_contact_known_hosts")
        expect(connection).to include("ansible_host" => "10.27.192.3", "ansible_ssh_args" => include("-o HostKeyAlias=#{host}"))
        expect(known.read.lines.map { _1.split.first(3).join(" ") }).to contain_exactly("other-vm.example.net #{other_key}", "#{host} #{new_key}")
        expect(lines(run)).to include("Connecting to #{host} at 10.27.192.3, the address its guest tools report, to trust its new SSH host key on first contact.",
                                      "Trusted #{host}'s new SSH host key: ED25519 #{fingerprint('new')}.")
        expect(change.reload.host_key_retrust_at).to be_nil
        # Its next run, a Retry, checks the key it pinned, in the shared file.
        retried = mount_after(change)
        expect([ retried.state, fake.join("known_used").read.strip ]).to eq([ "succeeded", known.to_s ])
        expect(connection.keys).not_to include("ansible_host")
        expect(lines(retried).grep(/Connecting|Trusted/)).to be_empty
      end

      it "takes the new key on that first contact even after a change of its DNS name, and only the pinned one from then on" do
        change = rebuild!
        change.update_columns(host_key_retrust_at: Time.current)
        renamed = ChangeRequest.new(root: "web", title: "Change web's DNS name", kind: "rename", renamed_from: "web", state: "applied", rename_step: "done", target_path: change.target_path, merged_at: Time.current,
                                    merge_sha: "d" * 40, rename_facts: { "dns" => [ "old.example.net", host ] }, files: [ { "write" => values } ], **ChangeRequest.requested_by(operator))
        renamed.save!(validate: false)
        expect(mount_after(change).state).to eq("succeeded")
        expect(connection["ansible_ssh_args"]).to include("StrictHostKeyChecking=accept-new", "ssh/first_contact_known_hosts")
        expect(mount_after(change).state).to eq("succeeded")
        expect(connection["ansible_ssh_args"]).to include("StrictHostKeyChecking=yes", "UserKnownHostsFile=#{known} ")
      end

      it "leaves the shared file and the mark when the run doesn't finish, so Retry tries again" do
        change = rebuild!
        change.update_columns(host_key_retrust_at: Time.current)
        answer("ok=1 changed=0 unreachable=0 failed=1")
        run = mount_after(change)
        expect(run.state).to eq("failed")
        expect(lines(run)).to include("web's run didn't finish, so its new SSH host key isn't trusted yet: Retry tries again.")
        expect(change.reload.host_key_retrust_at).to be_present
        expect(known.read).to eq("#{host} #{old_key}\nother-vm.example.net #{other_key}\n")
      end

      # Anywhere else a host key that changed still fails the run: nothing trusts it.
      it "never trusts a new key in another run: a plain volumes run, a rebuild's its apply didn't mark, or one for a change not applied" do
        before = known.read
        [ mount, mount_after(rebuild!) ].each do |run|
          expect(run.state).to eq("failed") # the instance offers the new key, and the old one is pinned
          expect(fake.join("known_used").read.strip).to eq(known.to_s)
          expect(lines(run).grep(/Connecting|Trusted/)).to be_empty
        end
        unapplied = rebuild!
        unapplied.update_columns(host_key_retrust_at: Time.current, state: "failed")
        expect(described_class.new.send(:with_rebuilt_host_key, unapplied, nil, workspaces, host, tenant: "web", name: "web") { :played }).to eq(:played) # no log: nothing to say
        expect(known.read).to eq(before)
      end

      it "refuses an address outside the tenant's pool, none, or an inventory name that isn't a host name, trusting nothing" do
        change = rebuild!
        change.update_columns(host_key_retrust_at: Time.current)
        allow(guest).to receive(:ipv4).and_return("192.0.2.9")
        run = mount_after(change)
        expect(run.failure_said).to eq("web's guest tools report 192.0.2.9, not one in tenant web's 10.27.192.0/28: its new SSH host key isn't trusted. Retry once it has its address")
        allow(guest).to receive(:ipv4).and_return(nil)
        allow_any_instance_of(described_class).to receive(:sleep) # rubocop:disable RSpec/AnyInstance
        stub_const("Runs::AnsibleWork::ADDRESS_WAIT", -1.second)
        expect(mount_after(change).failure_said).to start_with("web's guest tools report no address: its new SSH host key isn't trusted")
        allow(guest).to receive(:ipv4).and_raise(VsphereGuestinfo::Error, "no session")
        expect(mount_after(change).failure_said).to start_with("the worker couldn't read web's address over the vSphere API (no session)")
        job = described_class.new
        expect { job.send(:with_rebuilt_host_key, change, nil, workspaces, "bad host;", tenant: "web", name: "web") { :played } }
          .to raise_error(Runs::Failure, "the inventory's name for web (bad host;) isn't a host name")
        expect(change.reload.host_key_retrust_at).to be_present
        expect(known.read).to include(old_key)
      end

      # A legacy tenant has no pool: its file's network's /24 is checked instead (review of #359).
      it "takes an address in a legacy tenant only on its file's network, and refuses a network with no known subnet" do
        change = rebuild!
        change.update_columns(host_key_retrust_at: Time.current)
        allow(Tenant).to receive(:by_key).and_return(instance_double(Tenant, legacy?: true))
        allow(guest).to receive(:ipv4).and_return("10.28.1.9") # another card's, or a machine elsewhere
        expect(mount_after(change).failure_said).to eq("web's guest tools report 10.28.1.9, not one in the legacy public network's 10.28.0.0/24: its new SSH host key isn't trusted. " \
                                                       "Retry once it has its address")
        change.update_columns(files: [ { "write" => values.merge("network" => "protected") } ])
        allow(guest).to receive(:ipv4).and_return("10.28.0.9")
        expect(mount_after(change).failure_said).to start_with("web's guest tools report 10.28.0.9, not one in the legacy protected network's 10.27.0.0/24")

        unknown = "the console knows no network web's address must be on, so it can't be checked: its new SSH host key isn't trusted"
        allow(Tenants).to receive(:legacy_subnet).with("protected").and_return(nil)
        expect(mount_after(change).failure_said).to eq(unknown)
        change.update_columns(files: [ { "write" => values.merge("network" => "tenant") } ])
        expect(mount_after(change).failure_said).to eq(unknown)
        expect(change.reload.host_key_retrust_at).to be_present
        expect(known.read).to include(old_key)

        allow(Tenants).to receive(:legacy_subnet).and_call_original
        change.update_columns(files: [ { "write" => values.merge("network" => "public") } ])
        expect(mount_after(change).state).to eq("succeeded")
        expect(connection).to include("ansible_host" => "10.28.0.9")
        expect(change.reload.host_key_retrust_at).to be_nil
      end

      it "refuses a tenant the console doesn't know, without asking for an address" do
        change = rebuild!
        change.update_columns(host_key_retrust_at: Time.current)
        allow(Tenant).to receive(:by_key).and_return(nil)
        expect(mount_after(change).failure_said).to eq("the console knows no network web's address must be on, so it can't be checked: its new SSH host key isn't trusted")
        expect(guest).not_to have_received(:ipv4)
        expect(known.read).to include(old_key)
      end

      it "stops waiting for an address once the run is ended elsewhere" do
        change = rebuild!
        change.update_columns(host_key_retrust_at: Time.current)
        allow(guest).to receive(:ipv4) { Run.where(job_type: "volumes").update_all(state: "cancelled", finished_at: Time.current) && nil }
        allow_any_instance_of(described_class).to receive(:sleep) { raise "still polling" } # rubocop:disable RSpec/AnyInstance
        expect(mount_after(change).state).to eq("cancelled")
        expect(guest).to have_received(:ipv4).once
      end

      it "says when no key was pinned" do
        change = rebuild!
        change.update_columns(host_key_retrust_at: Time.current)
        fake.join("ansible-playbook").write("#!/bin/sh\ncat \"#{fake}/out\"\n") # reached, but nothing pinned
        run = mount_after(change)
        expect(lines(run)).to include("No SSH host key for #{host} was pinned in this run: Retry tries again.")
        expect(change.reload.host_key_retrust_at).to be_present
      end

      it "rewrites the shared file only under its lock" do
        change = rebuild!
        change.update_columns(host_key_retrust_at: Time.current)
        held = File.open("#{known}.lock", File::RDWR | File::CREAT, 0o600)
        held.flock(File::LOCK_EX)
        waited = nil
        allow_any_instance_of(File).to receive(:flock).and_wrap_original do |original, *args| # rubocop:disable RSpec/AnyInstance
          waited = [ original.call(File::LOCK_EX | File::LOCK_NB), known.read.include?(old_key) ]
          held.close
          original.call(*args)
        end
        expect(mount_after(change).state).to eq("succeeded")
        expect(waited).to eq([ false, true ]) # held elsewhere, and nothing rewritten yet
        expect(known.read).to include(new_key)
      end
    end

    it "takes only an applied rebuild of the same instance" do
      change = rebuild!
      other = ChangeRequest.create!(root: "web", title: "Resize web", kind: "resize", state: "applied", files: [ { "write" => values } ], **ChangeRequest.requested_by(operator))
      [ [ other, "isn't a rebuild of this instance" ] ].each do |wrong, message|
        expect { Runs.start!(job_type: "volumes", parameters: { tenant: "web", instance: "web", change_request: wrong.id }, actor: operator) }
          .to raise_error(Runs::Refused) { expect(_1.errors).to eq("change_request" => message) }
      end
      expect { Runs.start!(job_type: "volumes", parameters: { tenant: "web", instance: "other", change_request: change.id }, actor: operator) }.to raise_error(Runs::Refused)
    end
  end
end
