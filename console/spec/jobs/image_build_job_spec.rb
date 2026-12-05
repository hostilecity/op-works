require "rails_helper"

# The weekly image build (P3-BUILD, FR-3.1, ADR 0005): packer build of images/ at main's commit, from the latest Debian
# 13 point release, recording what it built.
RSpec.describe Runs::ImageBuildJob do
  include_context "terraform stand-ins"

  let(:images) { workspaces.join("images") }
  let(:iso_sha256) { "a" * 64 }
  let(:sums) { "#{'b' * 64}  debian-13.2.0-amd64-DVD-1.iso\n#{iso_sha256}  debian-13.2.0-amd64-netinst.iso\n#{'c' * 64}  debian-edu-13.2.0-amd64-netinst.iso\n" }
  let!(:sums_request) do
    stub_request(:get, Runs::ImageBuildJob::SUMS_URL).to_return(status: 200, body: sums)
  end
  let(:run) { Image.build!(actor: operator) }

  before do
    stub_const("Runs::ImageBuildJob::WORKSPACES", -> { workspaces })
    stub_const("Runs::ImageBuildJob::IMAGES", -> { images })
    stub_const("Runs::ImageBuildJob::PACKER_PLUGINS", -> { workspaces.join("packer-plugins") })
    stub_const("Runs::ImageBuildJob::PACKER_CACHE", -> { workspaces.join("packer-cache") })
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("IMAGE_BUILD_HTTP").and_return("192.168.1.10:8800")
    FileUtils.mkdir_p(fake.join("files/images"))
    fake.join("files/images/debian13.pkr.hcl").write("# the template\n")
    FileUtils.mkdir_p(fake.join("files/tf-config"))
    fake.join("files/tf-config/shared.tfvars").write(%(admin_user = "engineer"\nfleet_agent_version = "0.4.2"\n))
    # Packer: init, then build writes what the real template does: the OVA, its SHA-256, the package list and the manifest.
    fake.join("packer").write(<<~SH)
      #!/bin/sh
      FAKE_CALLS="#{fake}/calls"; export FAKE_CALLS
      ruby -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- packer "$@"
      [ "$1" = init ] && { echo "Installed plugin github.com/hashicorp/vsphere"; exit 0; }
      [ -f "#{fake}/checksum_mismatch" ] && { echo "==> vsphere-iso.debian13: Checksums did not match for /cache/debian-13.2.0-amd64-netinst.iso."; exit 1; }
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

  it "builds from the latest Debian 13 netinst and main's commit, and records what it built (FR-3.1)" do
    travel_to(Time.utc(2026, 11, 22, 3)) { described_class.perform_now(run.id) }
    expect(run.reload).to have_attributes(state: "succeeded", commit_sha: main_sha, started_by_label: operator.email)
    ova = images.join("debian13-2026-w47/debian13-2026-w47.ova")
    expect(image).to have_attributes(
      version: "debian13-2026-w47", state: "built", build_run: run, commit_sha: main_sha, debian_version: "13.2.0", iso_sha256:,
      iso_url: "https://cdimage.debian.org/cdimage/release/13.2.0/amd64/iso-cd/debian-13.2.0-amd64-netinst.iso",
      ova_path: ova.to_s, ova_sha256: Digest::SHA256.file(ova).hexdigest, agent_version: "0.4.2", package_count: 3, failure: nil
    )
    expect(image.package_list).to eq([ "base-files 13.8", "cloud-init 25.1-1", "openssh-server 1:10.0p1-7" ])
    expect(image.built_at).to be_present

    build = tool_calls("packer", "build").sole
    expect(build["args"]).to include("-on-error=cleanup", "-var=image_version=debian13-2026-w47", "-var=debian_version=13.2.0", "-var=iso_checksum=#{iso_sha256}",
                                     "-var=output_root=#{images}", "-var=insecure_connection=false", "-var=vsphere_server=esxi.lan",
                                     "-var=vsphere_user=svc-console", "-var=http_ip=192.168.1.10", "-var=http_port=8800")
    expect(build["dir"]).to end_with("/repo/images")
    expect(build["env"]).to include("PKR_VAR_vsphere_password" => "vsphere-#{'p' * 20}", "CHECKPOINT_DISABLE" => "1")
    expect(build["env"]["PKR_VAR_build_password"]).to match(/\A[A-Za-z0-9]{32}\z/)
    expect(build["args"].join(" ")).not_to include("vsphere-#{'p' * 20}") # never on a command line
    log = lines(run).join("\n")
    expect(log).not_to include("vsphere-#{'p' * 20}", build["env"]["PKR_VAR_build_password"])
    expect(log).to include("Building debian13-2026-w47.", "Debian 13.2.0:", "Built debian13-2026-w47:")
    expect(workspaces.children.map { _1.basename.to_s }).not_to include(run.id.to_s) # the workspace is gone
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
      started = Image.build!(actor: operator)
      described_class.perform_now(started.id)
      expect(started.reload.failure_reason).to eq(reason), file
      expect(Image.find_by!(build_run: started)).to have_attributes(state: "failed", failure: include(message))
      expect(images.glob("*")).to be_empty, file # partial output removed
      FileUtils.rm_f(fake.join(file))
    end
    week = Time.current.utc.strftime("%G-w%V")
    expect(Image.order(:id).pluck(:version)).to eq([ "debian13-#{week}", *(2..4).map { "debian13-#{week}-#{_1}" } ]) # one name per build
  end

  it "refuses what would steer the build: no preseed address, auto-loaded variables from git, a second build, no Debian 13" do
    allow(ENV).to receive(:[]).with("IMAGE_BUILD_HTTP").and_return(nil)
    described_class.perform_now(run.id)
    expect(lines(run).last).to include("IMAGE_BUILD_HTTP isn't set")
    expect(Image.count).to eq(0)

    allow(ENV).to receive(:[]).with("IMAGE_BUILD_HTTP").and_return("192.168.1.10:80") # a privileged port
    again = Image.build!(actor: operator)
    described_class.perform_now(again.id)
    expect(lines(again).last).to include("IMAGE_BUILD_HTTP isn't set")

    allow(ENV).to receive(:[]).with("IMAGE_BUILD_HTTP").and_return("192.168.1.10:8800")
    fake.join("files/images/x.auto.pkrvars.hcl").write(%(vsphere_server = "elsewhere"\n))
    steered = Image.build!(actor: operator)
    described_class.perform_now(steered.id)
    expect(steered.reload.failure_reason).to eq("error")
    expect(lines(steered).last).to include("images/x.auto.pkrvars.hcl would set build variables from git")
    expect(tool_calls("packer")).to be_empty
    fake.join("files/images/x.auto.pkrvars.hcl").delete

    fake.join("files/images/debian13.pkr.hcl").delete
    missing = Image.build!(actor: operator)
    described_class.perform_now(missing.id)
    expect(lines(missing).last).to include("the repository has no images/debian13.pkr.hcl")
    fake.join("files/images/debian13.pkr.hcl").write("# the template\n")

    busy = Image.build!(actor: operator)
    other = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "running", started_at: Time.current, heartbeat_at: Time.current,
                        **Run.starter_columns(operator))
    described_class.perform_now(busy.id)
    expect(lines(busy).last).to include("another image build is running")
    other.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current)

    stub_request(:get, Runs::ImageBuildJob::SUMS_URL).to_return(status: 200, body: "#{'d' * 64}  debian-14.0.0-amd64-netinst.iso\n")
    fourteen = Image.build!(actor: operator)
    described_class.perform_now(fourteen.id)
    expect(lines(fourteen).last).to include("lists no Debian 13 netinst ISO")
    stub_request(:get, Runs::ImageBuildJob::SUMS_URL).to_return(status: 404)
    gone = Image.build!(actor: operator)
    described_class.perform_now(gone.id)
    expect(lines(gone).last).to include("answered HTTP 404")
    stub_request(:get, Runs::ImageBuildJob::SUMS_URL).to_timeout
    unreachable = Image.build!(actor: operator)
    described_class.perform_now(unreachable.id)
    expect(lines(unreachable).last).to include("couldn't read Debian's SHA256SUMS")
  end

  it "records a build that stops unexpectedly as failed" do
    allow(Digest::SHA256).to receive(:file).and_raise(Errno::EACCES)
    described_class.perform_now(run.id)
    expect(image).to have_attributes(state: "failed", failure: "the build stopped (EACCES)")
  end

  it "records no agent release when shared.tfvars pins none" do
    fake.join("files/tf-config/shared.tfvars").delete
    described_class.perform_now(run.id)
    expect(image).to have_attributes(state: "built", agent_version: nil)
  end
end
