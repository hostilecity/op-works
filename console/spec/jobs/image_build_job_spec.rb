require "rails_helper"

# The weekly image build (P3-BUILD, FR-3.1, ADR 0005): packer build of images/ at main's commit, from the latest Debian
# 13 point release, recording what it built.
RSpec.describe Runs::ImageBuildJob do
  include_context "terraform stand-ins"

  let(:images) { workspaces.join("images") }
  let(:iso_sha256) { "a" * 64 }
  let(:sums) { "#{'b' * 64}  debian-13.2.0-amd64-DVD-1.iso\n#{iso_sha256}  debian-13.2.0-amd64-netinst.iso\n#{'c' * 64}  debian-edu-13.2.0-amd64-netinst.iso\n" }
  let!(:sums_request) do
    stub_request(:get, Runs::ImageSource::Debian::SUMS_URL).to_return(status: 200, body: sums)
  end
  let(:run) { Image.build!(family: "debian13", actor: operator) }

  before do
    stub_const("Runs::ImageBuildJob::WORKSPACES", -> { workspaces })
    stub_const("Runs::ImageBuildJob::IMAGES", -> { images })
    stub_const("Runs::ImageBuildJob::PACKER_PLUGINS", -> { workspaces.join("packer-plugins") })
    stub_const("Runs::ImageBuildJob::PACKER_CACHE", -> { workspaces.join("packer-cache") })
    stub_const("Runs::ImageBuildJob::PRESEEDS", -> { workspaces.join("preseed") })
    stub_const("Runs::ImageBuildJob::PLUGIN_CACHE", -> { workspaces.join("plugins") })
    FileUtils.mkdir_p(fake.join("files/tf-config/test-boot"))
    fake.join("files/tf-config/test-boot/main.tf").write("# the test boot root\n")
    # The test VM's report, through guestinfo (P3-GATES): every gate passes unless a spec says otherwise.
    allow_any_instance_of(VsphereGuestinfo).to receive(:read) { readings.shift || readings_last }
    allow_any_instance_of(described_class).to receive(:pause)
    allow(Open3).to receive(:capture2).and_call_original
    allow(Open3).to receive(:capture2).with("df", "-Pk", anything).and_return([ "Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sda1 100 1 #{20 * 1024 * 1024} 1% /rails\n", instance_double(Process::Status, success?: true) ])
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("IMAGE_BUILD_HTTP").and_return("192.168.1.10:8800")
    FileUtils.mkdir_p(fake.join("files/images"))
    fake.join("files/images/debian13.pkr.hcl").write("# the template\n")
    FileUtils.mkdir_p(fake.join("files/images/http"))
    fake.join("files/images/http/preseed.cfg.pkrtpl").write("d-i passwd/username string packer\nd-i passwd/user-password-crypted password ${build_password_hash}\n")
    FileUtils.mkdir_p(fake.join("files/tf-config"))
    fake.join("files/tf-config/shared.tfvars").write(%(admin_user = "engineer"\n))
    fake.join("files/tf-config/generated").mkpath
    fake.join("files", Generated::PersonalKeysFile::PATH).write(personal_keys_file)
    # The release the test boot verifies: the latest Fleet Security serves (owner, 2026-12-17; FleetReleases has its own spec).
    allow(Integrations::FleetReleases).to receive(:versions).and_return(%w[0.4.2 0.4.1])
    # Packer: init, then build writes what the real template does: the OVA, its SHA-256, the package list and the manifest.
    fake.join("packer").write(<<~SH)
      #!/bin/sh
      FAKE_CALLS="#{fake}/calls"; export FAKE_CALLS
      ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- packer "$@"
      [ "$1" = init ] && { echo "Installed plugin github.com/hashicorp/vsphere"; exit 0; }
      for arg; do case "$arg" in -var=preseed_url=*) url=${arg%/}; cp -r "#{workspaces}/preseed/${url##*/}" "#{fake}/served.cfg" ;; esac; done
      [ -f "#{fake}/guest_says_checksum" ] && { echo "==> vsphere-iso.debian13: Provisioning with shell script: scripts/base.sh"; echo "==> vsphere-iso.debian13: sha256sum: WARNING: 1 computed checksums did NOT match"; echo "==> vsphere-iso.debian13: Timeout waiting for SSH."; exit 1; }
      [ -f "#{fake}/checksum_mismatch" ] && { echo "==> vsphere-iso.debian13: Checksums did not match for /cache/debian-13.2.0-amd64-netinst.iso."; exit 1; }
      [ -f "#{fake}/no_address" ] && { echo "==> vsphere-iso.ubuntu2604: error: timeout waiting for IP address"; exit 1; }
      [ -f "#{fake}/build_fails" ] && { echo "==> vsphere-iso.debian13: Timeout waiting for SSH."; exit 1; }
      FAKE="#{fake}" ruby "#{fake}/build.rb" "$@"
      echo "Build 'vsphere-iso.debian13' finished."
    SH
    fake.join("build.rb").write(<<~'RUBY')
      require "json"
      require "digest"
      require "fileutils"
      fake = ENV.fetch("FAKE")
      vars = ARGV.grep(/\A-var=/).to_h { _1.delete_prefix("-var=").split("=", 2) }
      out = File.join(vars.fetch("output_root"), vars.fetch("image_version"))
      FileUtils.mkdir_p(out)
      ova = File.join(out, "#{vars["image_version"]}.ova")
      File.write(ova, "an ova")
      sha = File.exist?("#{fake}/wrong_sha") ? "0" * 64 : Digest::SHA256.file(ova).hexdigest
      File.write("#{ova}.sha256", "#{sha}  #{File.basename(ova)}\n")
      File.write(File.join(out, "packages.txt"), "base-files 13.8\ncloud-init 25.1-1\nnot a package line!\nopenssh-server 1:10.0p1-7\n")
      manifest = { builds: [ { custom_data: { ova_path: File.exist?("#{fake}/other_manifest") ? "/elsewhere.ova" : ova } } ] }
      File.write("manifest.json", manifest.to_json) unless File.exist?("#{fake}/no_manifest")
    RUBY
    FileUtils.chmod(0o755, fake.join("packer"))
  end

  def image = Image.sole

  let(:passing) { %({"started":"ok","cloud_init":"ok","disk":"ok","agent":"ok"}) }
  let(:readings) do # not there yet, booted, its checks started, then the report
    [ nil, VsphereGuestinfo::Reading.new(tools_running: true, values: {}), VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => %({"started":"ok"}) }) ]
  end
  let(:readings_last) { VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => passing }) }

  it "builds from the latest Debian 13 netinst and main's commit, and records what it built (FR-3.1)" do
    travel_to(Time.utc(2026, 11, 22, 3)) { described_class.perform_now(run.id) } # Sunday: names the week it starts
    expect(run.reload).to have_attributes(state: "succeeded", commit_sha: main_sha, started_by_label: operator.email)
    ova = images.join("debian13-2026-w48/debian13-2026-w48.ova")
    expect(image).to have_attributes(
      version: "debian13-2026-w48", state: "built", build_run: run, commit_sha: main_sha, os_version: "13.2.0", iso_sha256:,
      iso_url: "https://cdimage.debian.org/cdimage/release/13.2.0/amd64/iso-cd/debian-13.2.0-amd64-netinst.iso",
      ova_path: ova.to_s, ova_sha256: Digest::SHA256.file(ova).hexdigest, agent_version: "0.4.2", package_count: 3, failure: nil
    )
    expect(image.package_list).to eq([ "base-files 13.8", "cloud-init 25.1-1", "openssh-server 1:10.0p1-7" ])
    expect(image.built_at).to be_present

    build = tool_calls("packer", "build").sole
    expect(build["args"]).to include("-on-error=cleanup", "-var=image_version=debian13-2026-w48", "-var=debian_version=13.2.0", "-var=iso_checksum=#{iso_sha256}",
                                     "-var=output_root=#{images}", "-var=insecure_connection=false", "-var=vsphere_server=esxi.lan",
                                     "-var=vsphere_user=svc-console")
    url = build["args"].find { _1.start_with?("-var=preseed_url=") }.delete_prefix("-var=preseed_url=")
    expect(url).to match(%r{\Ahttp://192\.168\.1\.10:8800/\h{32}\.cfg\z})
    served = fake.join("served.cfg").read # the preseed as the server had it during the build: a crypt hash, no password
    hash = served[/user-password-crypted password (\S+)/, 1]
    expect(hash).to start_with("$6$")
    expect(build["env"]["PKR_VAR_build_password"].crypt(hash)).to eq(hash)
    expect(served).not_to include(build["env"]["PKR_VAR_build_password"])
    expect(workspaces.join("preseed").children).to be_empty # removed when the build ended
    expect(workspaces.join("packer-cache/debian13/.version").read).to eq("13.2.0")
    expect(build["dir"]).to end_with("/repo/images")
    expect(build["env"]).to include("PKR_VAR_vsphere_password" => "vsphere-#{'p' * 20}", "CHECKPOINT_DISABLE" => "1")
    expect(build["env"]["PKR_VAR_build_password"]).to match(/\A[A-Za-z0-9]{32}\z/)
    expect(build["args"].join(" ")).not_to include("vsphere-#{'p' * 20}") # never on a command line
    log = lines(run).join("\n")
    expect(log).not_to include("vsphere-#{'p' * 20}", build["env"]["PKR_VAR_build_password"])
    expect(log).to include("Building debian13-2026-w48.", "Debian 13.2.0:", "Packed debian13-2026-w48:", "Test boot: creating test-debian13-2026-w48",
                           "Test boot: test-debian13-2026-w48 removed.", "Built debian13-2026-w48: it passed every gate.")
    expect(image).to have_attributes(gates: Runs::ImageBuildJob::GATES.except("baseline").keys.index_with { "ok" }, failed_gate: nil)
    expect(log).not_to include("couldn't read") # every read answered
    apply, destroy = tool_calls("terraform", "apply").sole, tool_calls("terraform", "destroy").sole
    expect(apply["dir"]).to end_with("/repo/tf-config/test-boot")
    expect(apply["args"]).to include("-auto-approve", "-var=name=test-debian13-2026-w48", "-var=image_ovf=#{ova}", "-var=disk_gb=20", "-var=fleet_agent_version=0.4.2", "-var=vsphere_server=esxi.lan")
    expect(apply["args"].grep(/\A-var-file=/).map { _1[%r{tf-config/.+\z}] }).to eq(%w[tf-config/shared.tfvars tf-config/generated/ssh_keys.tfvars])
    expect(log).to include("Fleet agent 0.4.2: the latest release Fleet Security serves, which the test boot verifies.")
    expect(destroy["args"].grep(/\A-var/)).to eq(apply["args"].grep(/\A-var/))
    expect(apply["env"]).to include("TF_VAR_vsphere_password" => "vsphere-#{'p' * 20}", "TF_VAR_cloudflare_api_token" => "cf-token-#{'c' * 30}")
    expect(log).not_to include("cf-token-#{'c' * 30}")
    # Debian's commands whole, with what differs per build replaced: another family's needs don't change them (UBI-TEMPLATE).
    expect(build["args"].map { _1.sub(url, "URL") }).to eq([
      "build", "-color=false", "-on-error=cleanup", "-var=image_version=debian13-2026-w48", "-var=debian_version=13.2.0", "-var=iso_checksum=#{iso_sha256}", "-var=output_root=#{images}",
      "-var=insecure_connection=false", "-var=vsphere_server=esxi.lan", "-var=vsphere_user=svc-console", "-var=preseed_url=URL", *build["args"].grep(/\A-var=admin_user=/), "."
    ])
    expect(apply["args"].grep_v(/\A-var-file=/)).to eq([
      "apply", "-input=false", "-no-color", "-auto-approve", "-var=name=test-debian13-2026-w48", "-var=image_ovf=#{ova}", "-var=disk_gb=20", "-var=fleet_agent_version=0.4.2",
      "-var=vsphere_server=esxi.lan", "-var=vsphere_user=svc-console"
    ])
    expect((build["args"] + apply["args"]).grep(/network/)).to be_empty # the template's and the test boot's own, as before IMAGE_BUILD_NETWORK
    expect(workspaces.children.map { _1.basename.to_s }).not_to include(run.id.to_s) # the workspace is gone
  end

  it "gives the VM access user passwordless sudo in the image, and leaves the template's default when it isn't set" do
    Integration.for("vm_access").destroy!
    described_class.perform_now(run.id)
    expect(tool_calls("packer", "build").sole["args"].grep(/admin_user/)).to be_empty

    vm_access!(user: "ops")
    described_class.perform_now(Image.build!(family: "debian13", actor: operator).id)
    expect(tool_calls("packer", "build").last["args"]).to include("-var=admin_user=ops")
  end

  it "retires old builds no instance uses after a build, deleting their OVA, and keeps the default and those in use (FR-3.3)" do
    old = %w[debian13-2026-w30 debian13-2026-w31 debian13-2026-w32].map do |version|
      FileUtils.mkdir_p(images.join(version))
      images.join(version, "#{version}.ova").write("an ova")
      Image.create!(family: "debian13", version:, state: "built", build_run: run, built_at: 20.weeks.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64, ova_path: images.join(version, "#{version}.ova").to_s)
    end
    old.first.promote!(actor: operator)
    Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", ovf_path: old.second.ova_path)
    travel_to(Time.utc(2026, 11, 22, 3)) { described_class.perform_now(run.id) }
    expect(run.reload.state).to eq("succeeded")
    expect(old.map { _1.reload.retired? }).to eq([ false, false, true ])
    expect(images.children.map { _1.basename.to_s }).to contain_exactly("debian13-2026-w30", "debian13-2026-w31", "debian13-2026-w48")
    expect(AuditEvent.where(action: "image.retired").sole).to have_attributes(actor_type: "system", target_id: old.third.id)
    expect(lines(run).join("\n")).to include("Retired debian13-2026-w32: nothing uses it, and it is older than 8 weeks.")
  end

  # After a restore from a backup (OPS-CONSOLE-RECOVERY) the records don't know the newest instances.
  it "keeps an old image that an instance's file on main names, though no instance it knows uses it" do
    old = %w[debian13-2026-w31 debian13-2026-w32 debian13-2026-w33].map do |version|
      FileUtils.mkdir_p(images.join(version))
      Image.create!(family: "debian13", version:, state: "built", build_run: run, built_at: 20.weeks.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64, ova_path: images.join(version, "#{version}.ova").to_s)
    end
    { "tenants/shop" => old.first, "projects/fleet" => old.second }.each do |folder, image|
      FileUtils.mkdir_p(fake.join("files/tf-config", folder))
      fake.join("files/tf-config", folder, "instance_web-1.tf").write(%(module "web-1" {\n  ovf_path         = "#{image.ova_path}"\n}\n))
    end
    travel_to(Time.utc(2026, 11, 22, 3)) { described_class.perform_now(run.id) }
    expect(run.reload.state).to eq("succeeded")
    expect(old.map { _1.reload.retired? }).to eq([ false, false, true ])
    expect(images.children.map { _1.basename.to_s }).to contain_exactly("debian13-2026-w31", "debian13-2026-w32", "debian13-2026-w48")
    expect(lines(run).join("\n")).to include("Kept debian13-2026-w31: a file on main names it.", "Retired debian13-2026-w33")
  end

  it "keeps a passed build when retiring fails, and logs a folder it couldn't delete (R114-5, R114-7)" do
    stale = %w[debian13-2026-w31 debian13-2026-w32].map do |version|
      FileUtils.mkdir_p(images.join(version))
      Image.create!(family: "debian13", version:, state: "built", build_run: run, built_at: 20.weeks.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                    ova_path: images.join(version, "#{version}.ova").to_s)
    end
    allow(FileUtils).to receive(:rm_r).and_call_original
    allow(FileUtils).to receive(:rm_r).with(images.join("debian13-2026-w31"), secure: true).and_raise(Errno::EACCES, "debian13-2026-w31")
    travel_to(Time.utc(2026, 11, 22, 3)) { described_class.perform_now(run.id) }
    expect(run.reload.state).to eq("succeeded")
    expect(stale.map { _1.reload.retired? }).to eq([ true, true ])
    expect(lines(run).join("\n")).to include("Couldn't remove debian13-2026-w31's OVA (EACCES: Permission denied - debian13-2026-w31). Delete #{images.join('debian13-2026-w31')} by hand.",
                                             "Retired debian13-2026-w32")
  end

  it "skips retirement on an error without failing the build that passed (R114-5)" do
    allow(Image).to receive(:retirable).and_raise(ActiveRecord::ConnectionNotEstablished, "gone")
    travel_to(Time.utc(2026, 11, 22, 3)) { described_class.perform_now(run.id) }
    expect(run.reload.state).to eq("succeeded")
    expect(Image.sole).to have_attributes(state: "built")
    expect(images.join("debian13-2026-w48")).to exist
    expect(lines(run).join("\n")).to include("Skipped retiring old images: ConnectionNotEstablished: gone.")
  end

  it "stops before installing when the ISO's checksum doesn't match, keeping no image (FR-3.1)" do
    FileUtils.touch(fake.join("checksum_mismatch"))
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "check_failed")
    expect(image).to have_attributes(state: "failed", failure: "the ISO's SHA-256 didn't match Debian's SHA256SUMS: the build stopped before installing anything",
                                     iso_sha256:)
    expect(images.children).to be_empty
  end

  it "fails honestly: a build that fails, a missing manifest, a wrong OVA, or a checksum that doesn't match its file" do
    { "build_fails" => [ "exit_status", "packer build exited with status 1" ],
      "no_manifest" => [ "error", "Packer's manifest doesn't name debian13-" ],
      "other_manifest" => [ "error", "Packer's manifest doesn't name debian13-" ],
      "wrong_sha" => [ "check_failed", "SHA-256 isn't the one written beside it" ] }.each do |file, (reason, message)|
      FileUtils.touch(fake.join(file))
      started = Image.build!(family: "debian13", actor: operator)
      described_class.perform_now(started.id)
      expect(started.reload.failure_reason).to eq(reason), file
      expect(Image.find_by!(build_run: started)).to have_attributes(state: "failed", failure: include(message))
      expect(images.glob("*")).to be_empty, file # partial output removed
      FileUtils.rm_f(fake.join(file))
    end
    week = (Time.current.utc + 1.day).strftime("%G-w%V")
    expect(Image.order(:id).pluck(:version)).to eq([ "debian13-#{week}", *(2..4).map { "debian13-#{week}-#{_1}" } ]) # one name per build
  end

  it "refuses what would steer the build: no preseed address, auto-loaded variables from git, a second build, no Debian 13" do
    allow(ENV).to receive(:[]).with("IMAGE_BUILD_HTTP").and_return(nil)
    described_class.perform_now(run.id)
    expect(lines(run).last).to include("IMAGE_BUILD_HTTP isn't set")
    expect(Image.count).to eq(0)

    allow(ENV).to receive(:[]).with("IMAGE_BUILD_HTTP").and_return("192.168.1.10:80") # a privileged port
    again = Image.build!(family: "debian13", actor: operator)
    described_class.perform_now(again.id)
    expect(lines(again).last).to include("IMAGE_BUILD_HTTP isn't set")

    allow(ENV).to receive(:[]).with("IMAGE_BUILD_HTTP").and_return("192.168.1.10:8800")
    fake.join("files/images/x.auto.pkrvars.hcl").write(%(vsphere_server = "elsewhere"\n))
    steered = Image.build!(family: "debian13", actor: operator)
    described_class.perform_now(steered.id)
    expect(steered.reload.failure_reason).to eq("error")
    expect(lines(steered).last).to include("images/x.auto.pkrvars.hcl would set build variables from git")
    expect(tool_calls("packer")).to be_empty
    fake.join("files/images/x.auto.pkrvars.hcl").delete

    fake.join("files/images/debian13.pkr.hcl").delete
    missing = Image.build!(family: "debian13", actor: operator)
    described_class.perform_now(missing.id)
    expect(lines(missing).last).to include("the repository has no images/debian13.pkr.hcl")
    fake.join("files/images/debian13.pkr.hcl").write("# the template\n")

    busy = Image.build!(family: "debian13", actor: operator)
    other = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "running", started_at: Time.current, heartbeat_at: Time.current,
                        **Run.starter_columns(operator))
    expect { described_class.perform_now(busy.id) }.to have_enqueued_job(described_class).with(busy.id) # waits, queued
    expect(busy.reload.state).to eq("queued")
    busy.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current)
    other.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current)

    stub_request(:get, Runs::ImageSource::Debian::SUMS_URL).to_return(status: 200, body: "#{'d' * 64}  debian-14.0.0-amd64-netinst.iso\n")
    fourteen = Image.build!(family: "debian13", actor: operator)
    described_class.perform_now(fourteen.id)
    expect(lines(fourteen).last).to include("lists no Debian 13 netinst ISO")
    stub_request(:get, Runs::ImageSource::Debian::SUMS_URL).to_return(status: 404)
    gone = Image.build!(family: "debian13", actor: operator)
    described_class.perform_now(gone.id)
    expect(lines(gone).last).to include("answered HTTP 404")
    stub_request(:get, Runs::ImageSource::Debian::SUMS_URL).to_timeout
    unreachable = Image.build!(family: "debian13", actor: operator)
    described_class.perform_now(unreachable.id)
    expect(lines(unreachable).last).to include("couldn't read Debian's SHA256SUMS")
  end

  it "builds the weekly families one at a time, and one that is off beside them (ADR 0020)" do
    family!("ubuntu2604", enabled: false)
    expect(described_class.parameter_schema.validate({ "image" => "arch" }).last).to eq("image" => "must be one of debian13, ubuntu2604")
    ubuntu = Image.build!(family: "ubuntu2604", actor: operator)
    expect(described_class.new(run.id).concurrency_key).to eq("Runs::ImageBuildJob/image_build")
    expect(described_class.new(ubuntu.id).concurrency_key).to eq("Runs::ImageBuildJob/image_build:ubuntu2604")
    allow(ImageFamilies).to receive(:enabled_keys).and_return(%w[debian13 ubuntu2604])
    expect(described_class.new(ubuntu.id).concurrency_key).to eq("Runs::ImageBuildJob/image_build")
  end

  it "never makes Debian's build wait for one of a family that is off, which waits for Debian's" do
    family!("ubuntu2604", enabled: false)
    ubuntu = Image.build!(family: "ubuntu2604", actor: operator)
    ubuntu.update_columns(state: "running", started_at: Time.current, heartbeat_at: Time.current)
    run # queued
    expect { described_class.perform_now(run.id) }.not_to have_enqueued_job(described_class)
    expect(run.reload.state).to eq("succeeded")
    expect(image).to have_attributes(family: "debian13", state: "built")
    expect(ubuntu.reload.state).to eq("running") # nor ended for it

    ubuntu.update_columns(state: "queued", started_at: nil)
    run.update_columns(state: "running", finished_at: nil)
    expect { described_class.perform_now(ubuntu.id) }.to have_enqueued_job(described_class).with(ubuntu.id)
    expect(ubuntu.reload.state).to eq("queued")
  end

  it "keeps a build queued, tried again later, while another family's build is running" do
    run # queued first
    other = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "running", started_at: Time.current, heartbeat_at: Time.current,
                        **Run.starter_columns(operator))
    expect { described_class.perform_now(run.id) }.to have_enqueued_job(described_class).with(run.id)
    expect(run.reload.state).to eq("queued")
    other.update_columns(state: "succeeded", finished_at: Time.current)
  end

  it "records a build that stops unexpectedly as failed" do
    allow_any_instance_of(described_class).to receive(:sha256).and_raise(Errno::EACCES)
    described_class.perform_now(run.id)
    expect(image).to have_attributes(state: "failed", failure: "the build stopped (EACCES)")
  end

  it "builds without the agent check, saying why, while Fleet Security's releases can't be read (review of #337)" do
    allow(Integrations::FleetReleases).to receive(:versions).and_raise(Integrations::FleetReleases::Unreadable, "Couldn't reach Fleet Security (timed out)")
    readings_last.values["guestinfo.opworks.test"] = %({"started":"ok","cloud_init":"ok","disk":"ok","agent":"no fleet agent release was given to the test boot"})
    described_class.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
    expect(image).to have_attributes(state: "built", agent_version: nil, failed_gate: nil, gates: include("agent" => "skipped", "boots" => "ok"))
    expect(lines(run)).to include("Fleet agent: Fleet Security's releases can't be read (Couldn't reach Fleet Security (timed out)), so the test boot skips the agent check and the image records no agent version.")
    expect(tool_calls("terraform", "apply").sole["args"].grep(/fleet_agent_version/)).to be_empty
  end

  it "doesn't call a later failure a checksum mismatch because a guest printed one (review R93-5)" do
    FileUtils.touch(fake.join("guest_says_checksum"))
    described_class.perform_now(run.id)
    expect(run.reload.failure_reason).to eq("exit_status")
  end

  it "refuses a preseed address off the private LAN, a full volume, and a preseed template with other values (R93-3, R93-7)" do
    allow(ENV).to receive(:[]).with("IMAGE_BUILD_HTTP").and_return("0.0.0.0:8800")
    described_class.perform_now(run.id)
    expect(lines(run).last).to include("IMAGE_BUILD_HTTP isn't set as <private LAN address>:<port>")

    allow(ENV).to receive(:[]).with("IMAGE_BUILD_HTTP").and_return("10.1.2.3:8800")
    allow(Open3).to receive(:capture2).with("df", "-Pk", anything).and_return([ "x\n/dev/sda1 1 1 #{3 * 1024 * 1024} 1% /\n", instance_double(Process::Status, success?: true) ])
    full = Image.build!(family: "debian13", actor: operator)
    described_class.perform_now(full.id)
    expect(lines(full).last).to include("the worker's volume has 3 GB free; Debian 13 needs 8 GB to build")
    allow(Open3).to receive(:capture2).with("df", "-Pk", anything).and_return([ "", instance_double(Process::Status, success?: false) ])
    unknown = Image.build!(family: "debian13", actor: operator)
    described_class.perform_now(unknown.id)
    expect(lines(unknown).last).to include("has 0 GB free")
    allow(Open3).to receive(:capture2).with("df", "-Pk", anything).and_return([ "x\n/dev/sda1 1 1 #{20 * 1024 * 1024} 1% /\n", instance_double(Process::Status, success?: true) ])

    fake.join("files/images/http/preseed.cfg.pkrtpl").write("d-i passwd/user-password password ${build_password}\n")
    other = Image.build!(family: "debian13", actor: operator)
    described_class.perform_now(other.id)
    expect(lines(other).last).to include("takes only build_password_hash")
    fake.join("files/images/http/preseed.cfg.pkrtpl").delete
    none = Image.build!(family: "debian13", actor: operator)
    described_class.perform_now(none.id)
    expect(lines(none).last).to include("the repository has no images/http/preseed.cfg.pkrtpl")
    expect(workspaces.join("preseed").glob("*")).to be_empty
  end

  it "empties a family's ISO cache for its new point release, leaving the other family's, and keeps it for the same one (R93-7)" do
    cache = workspaces.join("packer-cache")
    %w[debian13 ubuntu2604].each { FileUtils.mkdir_p(cache.join(_1)) }
    [ "shared.iso", ".debian-version", "debian13/old.iso", "ubuntu2604/other.iso" ].each { cache.join(_1).write("x") } # the first two from before families had their own
    described_class.perform_now(run.id)
    expect(cache.glob("**/*", File::FNM_DOTMATCH).select(&:file?).map { _1.relative_path_from(cache).to_s }).to contain_exactly("debian13/.version", "ubuntu2604/other.iso")
    expect(tool_calls("packer", "build").sole["env"]["PACKER_CACHE_DIR"]).to eq(cache.join("debian13").to_s)
    cache.join("debian13/current.iso").write("13.2")
    again = Image.build!(family: "debian13", actor: operator)
    described_class.perform_now(again.id)
    expect(cache.join("debian13/current.iso")).to exist
  end

  # UBI-TEMPLATE. The family is off: only Build now builds it.
  describe "Ubuntu 26.04" do
    let(:signed) { file_fixture("ubuntu_sums") }
    let(:base) { "https://releases.ubuntu.com/26.04" }

    # A key made for these specs signs the list, in place of Ubuntu's: expired-keyring.gpg's ended in January 2025.
    def signed_by(signature, keyring: "keyring", list: signed.join("SHA256SUMS").read)
      stub_request(:get, "#{base}/SHA256SUMS").to_return(status: 200, body: list)
      stub_request(:get, "#{base}/SHA256SUMS.gpg").to_return(status: 200, body: signed.join("#{signature}.asc").read)
      FileUtils.mkdir_p(fake.join("files/images/keys"))
      FileUtils.cp(signed.join("#{keyring}.gpg"), fake.join("files/images/keys/ubuntu-cdimage.gpg"))
    end

    def build = Image.build!(family: "ubuntu2604", actor: operator).tap { described_class.perform_now(_1.id) }.reload

    let(:passing) { %({"started":"ok","cloud_init":"ok","disk":"ok","agent":"ok","baseline":"ok"}) }

    before do
      stub_const("Runs::ImageSource::Ubuntu::FINGERPRINT", "6DB53019418D436D0C1FE3A0EF67AF19097A0424")
      FileUtils.mkdir_p([ fake.join("files/images/ubuntu2604/http"), fake.join("files/images/scripts") ])
      fake.join("files/images/scripts/wait-first-boot.sh").write("#!/bin/sh\n")
      fake.join("files/images/ubuntu2604/ubuntu2604.pkr.hcl").write("# the template\n")
      fake.join("files/images/ubuntu2604/http/user-data.pkrtpl").write("#cloud-config\nautoinstall:\n  identity:\n    password: \"${build_password_hash}\"\n")
      signed_by("signed")
    end

    it "builds from the newest point release on Ubuntu's signed list, its installer's answers in a folder of their own" do
      ubuntu = travel_to(Time.utc(2027, 2, 21, 3)) { build }
      expect(ubuntu.state).to eq("succeeded")
      expect(image).to have_attributes(version: "ubuntu2604-2027-w08", family: "ubuntu2604", state: "built", os_version: "26.04.10", iso_sha256: "9" * 64, # over 26.04.2
                                       iso_url: "#{base}/ubuntu-26.04.10-live-server-amd64.iso")
      made = tool_calls("packer", "build").sole
      expect(made["args"]).to include("-var=os_version=26.04.10", "-var=iso_checksum=#{'9' * 64}")
      expect(made["args"].grep(/debian_version/)).to be_empty
      expect(made["dir"]).to end_with("/repo/images/ubuntu2604")
      booted = tool_calls("terraform", "apply").sole["args"]
      expect(booted).to include("-var=guest_id=ubuntu64Guest", %(-var=archives=["archive.ubuntu.com:80","security.ubuntu.com:80"]))
      expect(tool_calls("terraform", "destroy").sole["args"].grep(/\A-var/)).to eq(booted.grep(/\A-var/))
      expect(made["args"].find { _1.start_with?("-var=preseed_url=") }).to match(%r{=http://192\.168\.1\.10:8800/\h{32}/\z})
      served = fake.join("served.cfg")
      expect(served.children.map { _1.basename.to_s }).to contain_exactly("user-data", "meta-data")
      expect(served.join("meta-data").read).to eq("")
      hash = YAML.safe_load(served.join("user-data").read).dig("autoinstall", "identity", "password")
      expect(made["env"]["PKR_VAR_build_password"].crypt(hash)).to eq(hash)
      expect(workspaces.join("preseed").children).to be_empty # removed when the build ended
      expect(workspaces.join("packer-cache/ubuntu2604/.version").read).to eq("26.04.10")
      expect(lines(ubuntu).join("\n")).to include("Good signature from", "Ubuntu 26.04.10: #{base}/ubuntu-26.04.10-live-server-amd64.iso, SHA-256 #{'9' * 64} (from Ubuntu's SHA256SUMS).")
    end

    it "takes a list that a second key signed too" do
      signed_by("both")
      expect(build.state).to eq("succeeded")
    end

    it "stops before downloading the ISO when the list isn't signed by Ubuntu's key, or the key has expired" do
      why = ->(run) { [ run.failure_reason, Image.find_by!(build_run: run).failure ] }
      signed_by("another")
      expect(why.call(build)).to eq([ "check_failed", "Ubuntu's SHA256SUMS isn't signed by Ubuntu's key (6DB53019418D436D0C1FE3A0EF67AF19097A0424): the build stopped before downloading the ISO" ])
      signed_by("signed", list: signed.join("SHA256SUMS").read.sub("9" * 64, "8" * 64))
      expect(why.call(build).first).to eq("check_failed")
      stub_const("Runs::ImageSource::Ubuntu::FINGERPRINT", "464A2F0813985BB585C7E4E87705C10456678777")
      signed_by("expired", keyring: "expired-keyring")
      run = build
      expect(why.call(run).first).to eq("check_failed")
      expect(lines(run).join("\n")).to include("gpgv:") # its own words
      expect(tool_calls("packer")).to be_empty
    end

    it "says what is missing: the key, the signature, a server ISO of this release, or room for its larger ISO" do
      family!("ubuntu2604", enabled: false) # asked for on its own, so it says what is missing before it makes a record
      said = -> { lines(build).last }
      fake.join("files/images/keys/ubuntu-cdimage.gpg").delete
      expect(said.call).to include("main has no images/keys/ubuntu-cdimage.gpg, which a Ubuntu 26.04 LTS build needs. Merge it, then build again")
      signed_by("signed")
      stub_request(:get, "#{base}/SHA256SUMS.gpg").to_return(status: 404)
      expect(said.call).to include("Ubuntu's SHA256SUMS.gpg answered HTTP 404")
      allow_any_instance_of(Runs::ImageSource::Ubuntu).to receive(:verify!)
      stub_request(:get, "#{base}/SHA256SUMS").to_return(status: 200, body: "#{'a' * 64} *ubuntu-26.10-live-server-amd64.iso\n")
      expect(said.call).to include("no Ubuntu 26.04 live-server ISO in SHA256SUMS")
      allow(Open3).to receive(:capture2).with("df", "-Pk", anything).and_return([ "x\n/dev/sda1 1 1 #{10 * 1024 * 1024} 1% /\n", instance_double(Process::Status, success?: true) ])
      expect(said.call).to include("has 10 GB free; Ubuntu 26.04 LTS needs 20 GB to build, with room for a weekly build beside it: remove old OVAs")
    end

    it "says what to look at when the install never finished, which Packer sees only as no address" do
      FileUtils.touch(fake.join("no_address"))
      run = build
      expect(run.failure_reason).to eq("exit_status")
      expect(image.failure).to start_with("packer build exited with status 1: the install didn't finish.").and include("archive.ubuntu.com:80 and security.ubuntu.com:80", "docs/runbooks/ubuntu-image.md")
      FileUtils.rm(fake.join("no_address"))
      FileUtils.touch(fake.join("build_fails"))
      build
      expect(Image.newest_first.first.failure).to eq("packer build exited with status 1")
    end

    it "fails an image whose test boot leaves the user data readable on the host, without showing it" do
      reads = []
      left = "the user data"
      allow_any_instance_of(VsphereGuestinfo).to receive(:read) do |_, name, prefix:|
        reads << [ name, prefix ]
        next readings_last if prefix == "opworks.test"
        raise VsphereGuestinfo::Error, "the host answered HTTP 500" if left == :error
        next if left == :gone

        VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.userdata" => left, "guestinfo.userdata.encoding" => "" })
      end
      run = build
      expect(image).to have_attributes(state: "failed", failed_gate: "cloud_init", failure: include("the host can still read the user data"))
      expect(reads.last).to eq([ "test-#{image.version}", "userdata" ])
      expect(lines(run).join("\n")).not_to include("the user data\n")
      expect(tool_calls("terraform", "destroy").size).to eq(1)
      left = :error
      build
      expect(Image.newest_first.first.failure).to include("couldn't check that the user data was written over: the host answered HTTP 500")
      left = :gone # no VM by that name
      build
      gone = Image.newest_first.first
      expect(gone).to have_attributes(state: "failed", failed_gate: "cloud_init", failure: include("couldn't check that the user data was written over: the host has no test-#{gone.version}"))
      left = "---"
      build
      expect(Image.newest_first.first).to be_built
      reads.clear
      described_class.perform_now(Image.build!(family: "debian13", actor: operator).id) # Debian's test boot asks what it always did
      expect(reads.map(&:last).uniq).to eq([ "opworks.test" ])
    end

    it "refuses a file in its folder that would set the build's variables, and says which template is missing" do
      family!("ubuntu2604", enabled: false) # asked for on its own, so it says what is missing before it makes a record
      auto = fake.join("files/images/ubuntu2604/x.auto.pkrvars.hcl")
      auto.write(%(vsphere_server = "elsewhere"\n))
      expect(lines(build).last).to include("images/ubuntu2604/x.auto.pkrvars.hcl would set build variables from git")
      auto.delete
      fake.join("files/images/ubuntu2604/http/user-data.pkrtpl").delete
      expect(Image.sole.failure).to include("would set build variables")
      expect(lines(build).last).to include("main has no images/ubuntu2604/http/user-data.pkrtpl, which")
      fake.join("files/images/ubuntu2604/ubuntu2604.pkr.hcl").delete
      expect(lines(build).last).to include("main has no images/ubuntu2604/ubuntu2604.pkr.hcl and images/ubuntu2604/http/user-data.pkrtpl, which")
      expect(Image.count).to eq(1) # neither recorded an image
      expect(tool_calls("packer")).to be_empty
    end

    it "cleans up only its own old images, and leaves Debian's to Debian's builds" do
      old = lambda do |family|
        Image.create!(family:, version: "#{family}-2026-w01", build_run: run, state: "built", commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64, ova_path: "/x/#{family}.ova", built_at: 30.weeks.ago).tap do
          Image.create!(family:, version: "#{family}-2026-w02", build_run: run, state: "built", commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64, ova_path: "/x/#{family}-2.ova", built_at: 29.weeks.ago)
        end
      end
      debian, ubuntu = old.call("debian13"), old.call("ubuntu2604")
      expect(build.state).to eq("succeeded")
      expect([ debian, ubuntu ].map { _1.reload.retired? }).to eq([ false, true ])
      described_class.perform_now(run.id)
      expect(debian.reload).to be_retired
    end

    it "never puts an Ubuntu Pro token in an image (ADR 0022)" do
      fake.join("files/images/ubuntu2604/http/user-data.pkrtpl").write("autoinstall:\n  ubuntu-pro:\n    token: x\n")
      expect(lines(build).last).to include("would attach Ubuntu Pro to the image")
      expect(workspaces.join("preseed").glob("*")).to be_empty
    end
  end

  it "hashes the OVA in chunks, beating between them (R93-8)" do
    stub_const("Runs::ImageBuildJob::HASH_CHUNK", 2)
    beats = 0
    allow_any_instance_of(Run).to receive(:beat!).and_wrap_original { |original, *args, **kwargs| beats += 1; original.call(*args, **kwargs) }
    described_class.perform_now(run.id)
    expect(image).to be_built
    expect(beats).to be >= 3 # "an ova" is three chunks of two bytes
  end

  describe "a build a stopped worker left (review R93-4)" do
    it "fails its image when its run is recovered" do
      run.update_columns(state: "running", started_at: 10.minutes.ago, heartbeat_at: 10.minutes.ago)
      left = Image.create!(family: "debian13", version: "debian13-2026-w48", build_run: run)
      Runs.recover_interrupted!
      expect(left.reload).to have_attributes(state: "failed", failure: include("Interrupted: the worker stopped"))
    end

    it "removes partial output and stray preseeds when the worker starts, keeping built images and a live build's" do
      built = Image.create!(family: "debian13", version: "debian13-2026-w46", build_run: run, state: "built", commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_path: "/x.ova",
                            ova_sha256: "c" * 64, built_at: Time.current)
      FileUtils.mkdir_p([ images.join(built.version), images.join("debian13-2026-w47"), workspaces.join("preseed") ])
      workspaces.join("preseed/#{'a' * 32}.cfg").write("x")
      FileUtils.mkdir_p(workspaces.join("preseed/#{'c' * 32}")) # Ubuntu's, whose user-data has the build password's hash
      workspaces.join("preseed/#{'c' * 32}/user-data").write("x")
      expect(described_class.sweep!).to eq(3)
      expect(images.children.map { _1.basename.to_s }).to eq([ built.version ])
      expect(workspaces.join("preseed").children).to be_empty

      run.update_columns(state: "running", started_at: Time.current)
      Image.create!(family: "debian13", version: "debian13-2026-w48", build_run: run)
      FileUtils.mkdir_p(images.join("debian13-2026-w48"))
      workspaces.join("preseed/#{'b' * 32}.cfg").write("x")
      FileUtils.mkdir_p(workspaces.join("preseed/#{'d' * 32}"))
      expect(described_class.sweep!).to eq(0) # the live build keeps its output and its preseed
      FileUtils.rm_rf(workspaces.join("preseed"))
      expect(described_class.sweep!).to eq(0)
    end
  end

  # A database restored from an older backup, or made new (OPS-CONSOLE-RECOVERY), beside the images as they are.
  describe "an image the records don't know" do
    def folder(version, *files) = images.join(version).tap { |dir| FileUtils.mkdir_p(dir) && files.each { dir.join(_1).write("0" * 64) } }

    def record(version, state) = Image.create!(family: "debian13", version:, build_run: run, state:)

    it "stays when the worker starts, unless its build failed with the OVA cut off and nothing names it" do
      unknown = folder("debian13-2026-w50", "debian13-2026-w50.ova", "debian13-2026-w50.ova.sha256")
      by_hand = folder("debian13-2026-w49", "debian13-2026-w49.ova")
      record("debian13-2026-w48", "failed") # building when the backup was taken, finished since
      finished = folder("debian13-2026-w48", "debian13-2026-w48.ova", "debian13-2026-w48.ova.sha256")
      %w[debian13-2026-w47 debian13-2026-w46].each { record(_1, "failed") }
      cut_off = folder("debian13-2026-w47", "debian13-2026-w47.ova")
      named = folder("debian13-2026-w46", "debian13-2026-w46.ova")
      allow(Image).to receive(:paths_in_use).and_return(Set[named.join("debian13-2026-w46.ova").to_s])
      partial = folder("debian13-2026-w45", "disk.vmdk")

      expect(described_class.sweep!).to eq(2)
      expect([ unknown, by_hand, finished, named ]).to all(exist)
      expect([ cut_off, partial ].map(&:exist?)).to eq([ false, false ])
    end

    it "never gives its name to a new build, which would delete it when it failed" do
      taken = folder(Image.next_version("debian13"), "x.ova")
      described_class.perform_now(run.id)
      expect(Image.sole.version).to eq("#{taken.basename}-2")
      expect(taken.join("x.ova")).to exist
    end
  end

  # A tenant of the builds' own (docs/runbooks/image-tenant.md). Unset, nothing names a network: every spec above.
  describe "on the network IMAGE_BUILD_NETWORK names" do
    let(:old) do
      FileUtils.mkdir_p(images.join("debian13-2026-w40"))
      ova = images.join("debian13-2026-w40/debian13-2026-w40.ova").tap { _1.write("an ova") }
      Image.create!(family: "debian13", version: "debian13-2026-w40", state: "built", build_run: run, built_at: 1.week.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64, ova_path: ova.to_s)
    end
    let(:new) { Image.where.not(id: old.id).sole }

    def reports(reach) = readings.unshift(VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => { started: "ok", cloud_init: "ok", reach: }.compact.to_json }))

    before do
      allow(ENV).to receive(:[]).with("IMAGE_BUILD_NETWORK").and_return("t_images")
      allow_any_instance_of(VsphereGuestinfo).to receive(:ipv4).and_return("10.27.192.20")
      allow(Socket).to receive(:tcp).with("10.27.192.20", 22, connect_timeout: 5).and_yield.and_return(true)
      old
    end

    it "checks it from a VM made from the image there is, then builds and test-boots there" do
      reports("ok")
      described_class.perform_now(run.id)
      expect(run.reload.state).to eq("succeeded")
      check, test = tool_calls("terraform", "apply").map { _1["args"] }
      expect(check).to include("-var=name=check-#{new.version}", "-var=image_ovf=#{old.ova_path}", "-var=image_network=t_images", "-var=check_preseed=192.168.1.10:8800", "-var=fleet_agent_version=0.4.2")
      expect(test).to include("-var=name=test-#{new.version}", "-var=image_ovf=#{new.ova_path}", "-var=image_network=t_images")
      expect(test.grep(/check_preseed/)).to be_empty
      expect(tool_calls("packer", "build").sole["args"]).to include("-var=network=t_images")
      expect(calls.map { _1.values_at("tool", "args").flatten.first(2) } & [ %w[terraform apply], %w[terraform destroy], %w[packer build] ]).to eq([ %w[terraform apply], %w[terraform destroy], %w[packer build] ])
      expect(lines(run)).to include("Network check: check-#{new.version} removed.", "Network t_images: a VM there reaches what a build needs, and the worker reaches it.")
    end

    it "builds nothing when something can't be reached, saying what, and removes the VM" do
      reports("deb.debian.org:80, 192.168.1.10:8800")
      described_class.perform_now(run.id)
      expect(new).to have_attributes(state: "failed", failure: "VMs on network t_images can't reach deb.debian.org:80, 192.168.1.10:8800: see docs/runbooks/image-tenant.md. Nothing was built.")
      expect(tool_calls("packer")).to be_empty
      expect(tool_calls("terraform", "destroy").size).to eq(1)
    end

    it "says when the console can't get into a VM there, when it got no address, and when that can't be told" do
      failure = lambda do |reach = "ok"|
        reports(reach)
        described_class.perform_now(Image.build!(family: "debian13", actor: operator).id)
        Image.order(:id).last.failure
      end
      run.update_columns(state: "succeeded", finished_at: Time.current) # one queued build at a time
      allow(Socket).to receive(:tcp).and_raise(Errno::ETIMEDOUT)
      expect(failure.()).to eq("The console can't reach VMs on network t_images over SSH: see docs/runbooks/image-tenant.md. Nothing was built.")
      expect(failure.("deb.debian.org:80")).to start_with("VMs on network t_images can't reach deb.debian.org:80, and the console can't reach VMs on network t_images over SSH: see")
      allow_any_instance_of(VsphereGuestinfo).to receive(:ipv4).and_return(nil)
      expect(failure.()).to eq("A VM on network t_images got no address: see docs/runbooks/image-tenant.md. Nothing was built.")
      allow_any_instance_of(VsphereGuestinfo).to receive(:ipv4).and_raise(VsphereGuestinfo::Error, "the host answered HTTP 500")
      expect(failure.()).to eq("Network t_images couldn't be checked: couldn't read the VM over the vSphere API: the host answered HTTP 500. Nothing was built.")
      readings.unshift(VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => "{" }))
      described_class.perform_now(Image.build!(family: "debian13", actor: operator).id)
      expect(Image.order(:id).last.failure).to eq("Network t_images couldn't be checked: the VM's report wasn't JSON. Nothing was built.")
      FileUtils.touch(fake.join("apply_fails"))
      expect(failure.()).to match(/\ANetwork t_images couldn't be checked: Terraform couldn't create or start check-\S+: see the log above\. Nothing was built\.\z/)
      expect(tool_calls("packer")).to be_empty
    end

    it "says so when the provider gave up waiting for the VM's address, in the check and in a test boot" do
      terraform = fake.join("terraform")
      terraform.write(terraform.read.sub("apply) ", 'apply) echo "Error: timeout waiting for an available IP address"; '))
      FileUtils.touch(fake.join("apply_fails"))
      described_class.perform_now(run.id)
      expect(new.failure).to eq("A VM on network t_images got no address: see docs/runbooks/image-tenant.md. Nothing was built.")
      allow(ENV).to receive(:[]).with("IMAGE_BUILD_NETWORK").and_return(nil)
      described_class.perform_now(Image.build!(family: "debian13", actor: operator).id)
      expect(Image.order(:id).last.failure).to eq("failed the Boots gate: it got no address within 5 minutes: it didn't boot, or DHCP gave it none.")
    end

    it "builds nothing when the check's VM couldn't be removed, and names it beside what else failed" do
      left = -> { "check-#{Image.order(:id).last.version} couldn't be removed: remove it in the ESXi host client. Nothing was built." }
      build = -> { described_class.perform_now(Image.build!(family: "debian13", actor: operator).id).then { Image.order(:id).last.failure } }
      run.update_columns(state: "succeeded", finished_at: Time.current) # one queued build at a time
      FileUtils.touch(fake.join("destroy_fails"))
      reports("ok")
      expect(build.()).to eq(left.())
      reports("deb.debian.org:80")
      expect(build.()).to eq("VMs on network t_images can't reach deb.debian.org:80: see docs/runbooks/image-tenant.md. #{left.()}")
      reports("ok")
      allow_any_instance_of(VsphereGuestinfo).to receive(:ipv4).and_raise(VsphereGuestinfo::Error, "the host answered HTTP 500")
      expect(build.()).to eq("Network t_images couldn't be checked: couldn't read the VM over the vSphere API: the host answered HTTP 500. #{left.()}")
      expect(tool_calls("packer")).to be_empty
    end

    it "goes on without the check while there is no image to make a VM from, and refuses a name that isn't one" do
      FileUtils.rm_rf(images.join(old.version))
      described_class.perform_now(run.id)
      expect(new).to be_built
      expect(lines(run)).to include("Network t_images isn't checked: there is no image yet to make a VM from.")
      allow(ENV).to receive(:[]).with("IMAGE_BUILD_NETWORK").and_return("x\ny")
      again = Image.build!(family: "debian13", actor: operator)
      described_class.perform_now(again.id)
      expect(lines(again).last).to include("IMAGE_BUILD_NETWORK isn't a port group's name")
    end
  end

  describe "the test boot's gates (P3-GATES, AC-3.2)" do
    it "fails the build on a gate the VM reports, naming it, and removes the VM all the same" do
      readings.push(VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => %({"cloud_init":"ok","disk":"the root filesystem is 9 GB, not grown to the 20 GB disk","agent":"ok"}) }))
      readings.shift(3)
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "check_failed")
      expect(image).to have_attributes(state: "failed", failed_gate: "disk", failure: "failed the Disk grows gate: the root filesystem is 9 GB, not grown to the 20 GB disk.")
      expect(image.gates).to eq("boots" => "ok", "cloud_init" => "ok", "disk" => "the root filesystem is 9 GB, not grown to the 20 GB disk", "agent" => "ok", "cleanup" => "ok")
      expect(tool_calls("terraform", "destroy").size).to eq(1)
      expect(images.children).to be_empty # a failed build keeps no OVA
    end

    it "names the boot gate when the VM can't be created, or its tools never start, and cloud-init when no report comes" do
      FileUtils.touch(fake.join("apply_fails"))
      described_class.perform_now(run.id)
      expect(image).to have_attributes(failed_gate: "boots", failure: start_with("failed the Boots gate: Terraform couldn't create or start test-"))
      expect(tool_calls("terraform", "destroy").size).to eq(1) # a half-made VM goes too
    end

    it "times out on a VM that never boots or never reports" do
      stub_const("Runs::ImageBuildJob::TEST_TIMEOUT", 0.seconds)
      readings.replace([ nil ])
      allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_return(nil)
      described_class.perform_now(run.id)
      expect(image).to have_attributes(failed_gate: "boots", failure: "failed the Boots gate: its guest tools didn't start within 0 minutes.")
    end

    it "tells a VM whose checks never reported from one whose checks hung (R108-6)" do
      stub_const("Runs::ImageBuildJob::TEST_TIMEOUT", 0.seconds)
      allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_return(VsphereGuestinfo::Reading.new(tools_running: true, values: {}))
      described_class.perform_now(run.id)
      expect(image).to have_attributes(failed_gate: "cloud_init", failure: "failed the cloud-init completes gate: no report within 0 minutes: the checks never ran, or the host keeps guests from writing guestinfo.")
      Image.delete_all
      second = Image.build!(family: "debian13", actor: operator)
      allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_return(VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => %({"started":"ok"}) }))
      described_class.perform_now(second.id)
      expect(Image.sole.failure).to eq("failed the cloud-init completes gate: the checks started but didn't finish within 0 minutes: cloud-init or the agent check hung.")
    end

    it "rides out a few read errors in a row, and gives up after more, or at once on a refused sign-in (R108-4)" do
      calls = 0
      allow_any_instance_of(VsphereGuestinfo).to receive(:read) do
        calls += 1
        raise Integrations::Http::Unreachable, "esxi.lan didn't answer within 10 seconds" if calls <= 4

        readings_last
      end
      described_class.perform_now(run.id)
      expect(image).to have_attributes(state: "built")
      expect(lines(run).grep(/couldn't read test-/).size).to eq(4)
      Image.delete_all
      second = Image.build!(family: "debian13", actor: operator)
      allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_raise(Integrations::Http::Unreachable, "busy")
      described_class.perform_now(second.id)
      expect(Image.sole.failure).to eq("failed the Boots gate: couldn't read the VM over the vSphere API: busy.")
      Image.delete_all
      third = Image.build!(family: "debian13", actor: operator)
      allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_raise(VsphereGuestinfo::Refused, "the host refused the sign-in: HTTP 500")
      described_class.perform_now(third.id)
      expect(Image.sole.failure).to eq("failed the Boots gate: couldn't read the VM over the vSphere API: the host refused the sign-in: HTTP 500.")
      expect(lines(third.reload).grep(/couldn't read test-/)).to be_empty # no retry
    end

    it "stops polling when the run is ended elsewhere, still removing the VM, and never marks the image built (R108-5)" do
      allow_any_instance_of(VsphereGuestinfo).to receive(:read) { run.update_columns(state: "failed", failure_reason: "interrupted"); raise Runs::Ended }
      described_class.perform_now(run.id)
      expect(image.state).to eq("failed") # never built
      expect(tool_calls("terraform", "destroy").size).to eq(1)
      expect(lines(run).join("\n")).to include("Test boot: test-#{image.version} removed.")
    end

    it "doesn't mark the image built when the run ended just after its gates passed" do
      allow_any_instance_of(Run).to receive(:beat!).and_wrap_original { |original, *args, **kw| Image.sole.gates.empty? ? original.call(*args, **kw) : false }
      described_class.perform_now(run.id)
      expect(image.state).to eq("failed")
    end

    it "fails on a report that isn't JSON, a gate it leaves out, or a host it can't read" do
      allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_return(VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => "{oops" }))
      described_class.perform_now(run.id)
      expect(image.reload).to have_attributes(failed_gate: "cloud_init", failure: "failed the cloud-init completes gate: the VM's report wasn't JSON.")
      Image.delete_all
      second = Image.build!(family: "debian13", actor: operator)
      allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_return(VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => %({"cloud_init":"ok","disk":"ok"}) }))
      described_class.perform_now(second.id)
      expect(Image.sole).to have_attributes(failed_gate: "agent", failure: "failed the Agent release verifies gate: not reported.")
      Image.delete_all
      third = Image.build!(family: "debian13", actor: operator)
      allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_raise(VsphereGuestinfo::Refused, "the host refused the sign-in: HTTP 500")
      described_class.perform_now(third.id)
      expect(Image.sole).to have_attributes(failed_gate: "boots", failure: "failed the Boots gate: couldn't read the VM over the vSphere API: the host refused the sign-in: HTTP 500.")
      Image.delete_all
      fourth = Image.build!(family: "debian13", actor: operator)
      allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_return(VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => "[1]" }))
      described_class.perform_now(fourth.id)
      expect(Image.sole.failure).to eq("failed the cloud-init completes gate: the VM's report wasn't JSON.")
    end

    it "fails the cleanup gate when the test VM couldn't be removed, and says so beside another failed gate (R108-8)" do
      FileUtils.touch(fake.join("destroy_fails"))
      described_class.perform_now(run.id)
      expect(image).to have_attributes(state: "failed", failed_gate: "cleanup",
                                       failure: "failed the Test instance removed gate: test-#{image.version} couldn't be removed: remove it in the ESXi host client.")
      expect(lines(run).join("\n")).to include("Test boot: test-#{image.version} couldn't be removed")
      Image.delete_all
      second = Image.build!(family: "debian13", actor: operator)
      FileUtils.touch(fake.join("apply_fails"))
      described_class.perform_now(second.id)
      expect(Image.sole.failure).to end_with("see the log above. And test-#{Image.sole.version} couldn't be removed: remove it in the ESXi host client.")
    end

    it "counts a destroy that raises as a VM left behind" do
      allow_any_instance_of(Runs::Command).to receive(:run).and_wrap_original do |original, argv, **kw|
        raise Runs::Failure.new("error", "terraform timed out") if argv[1] == "destroy"

        original.call(argv, **kw)
      end
      described_class.perform_now(run.id)
      expect(image.failed_gate).to eq("cleanup")
      expect(lines(run).join("\n")).to include("Test boot: terraform destroy stopped (Failure).")
    end

    describe "the baseline gate (UBI-GATES)" do
      let(:said) { "snapd installed; source resolute-backports from archive.ubuntu.com" }
      let(:passing) { { started: "ok", cloud_init: "ok", disk: "ok", agent: "ok", baseline: said }.to_json }

      it "is nothing to a family that has it off: its test VM is given no check, and the image has no such gate" do
        described_class.perform_now(run.id)
        expect(run.reload.state).to eq("succeeded")
        expect(image).to have_attributes(state: "built", failed_gate: nil, gates: { "boots" => "ok", "cloud_init" => "ok", "disk" => "ok", "agent" => "ok", "cleanup" => "ok" })
        expect(tool_calls("terraform", "apply").sole["args"].grep(/baseline/)).to be_empty
      end

      context "with it on" do
        before { allow(ImageFamilies).to receive(:all).and_return("debian13" => ImageFamilies.fetch("debian13").with(baseline_gate: true)) }

        it "fails an image that differs, naming what was found" do
          described_class.perform_now(run.id)
          expect(image).to have_attributes(state: "failed", failed_gate: "baseline", failed_gate_label: "Baseline", failure: "failed the Baseline gate: #{said}.")
          expect(image.gates).to include("agent" => "ok", "baseline" => said, "cleanup" => "ok")
          expect(tool_calls("terraform", "apply").sole["args"]).to include("-var=baseline=debian13")
        end

        it "takes only a plain ok, and one line of plain characters, from the VM" do
          { "ok\n" => "not reported", "snapd\r\n installed\e[31m\u202E" => "snapd installed [31m", 7 => "not reported" }.each do |given, recorded|
            Image.delete_all
            allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_return(VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => { cloud_init: "ok", disk: "ok", agent: "ok", baseline: given }.to_json }))
            described_class.perform_now(Image.build!(family: "debian13", actor: operator).id)
            expect(Image.sole.failure).to eq("failed the Baseline gate: #{recorded}.")
          end
        end

        it "fails one whose test boot says nothing of it, and passes one that matches" do
          allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_return(VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => %({"cloud_init":"ok","disk":"ok","agent":"ok"}) }))
          described_class.perform_now(run.id)
          expect(image.failure).to eq("failed the Baseline gate: not reported.")
          Image.delete_all
          allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_return(VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => passing.sub(said, "ok") }))
          described_class.perform_now(Image.build!(family: "debian13", actor: operator).id)
          expect(Image.sole).to have_attributes(state: "built", gates: include("baseline" => "ok"))
        end
      end
    end

    it "passes an image whose cloud-init finished with warnings, and records them" do
      warned = %({"started":"ok","cloud_init":"ok","disk":"ok","agent":"ok","warnings":"a key is deprecated"})
      allow_any_instance_of(VsphereGuestinfo).to receive(:read).and_return(VsphereGuestinfo::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => warned }))
      described_class.perform_now(run.id)
      expect(image).to have_attributes(state: "built", gates: include("cloud_init" => "ok", "warnings" => "a key is deprecated"))
      expect(lines(run)).to include("Test boot: cloud-init finished with warnings: a key is deprecated.")
    end

    it "refuses a repository without the test boot root" do
      fake.join("files/tf-config/test-boot/main.tf").delete
      described_class.perform_now(run.id)
      expect(image.failure).to eq("the repository has no tf-config/test-boot: the image can't be test-booted")
      expect(tool_calls("terraform")).to be_empty
    end
  end
end
