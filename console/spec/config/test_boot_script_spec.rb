require "rails_helper"
require "open3"

# What the image test boot reports from inside its VM (tf-config/modules/cloud-init's test-boot.sh), with stand-ins for what
# only a VM has. Its network check has a spec of its own (network_check_script_spec.rb).
RSpec.describe "the test boot's script" do
  let(:dir) { Pathname(Dir.mktmpdir) }

  after { FileUtils.rm_rf(dir) }

  def tool(name, body)
    dir.join(name).write("#!/bin/sh\n#{body}\n")
    dir.join(name).chmod(0o755)
  end

  # cloud_init: its exit status and what it says of itself. agent: the last line of a check of the release that failed.
  # clock: whether the time source has set it. baseline: what the check prints, or nil for a test boot without one.
  def reported(cloud_init: [ 0, {} ], agent: nil, clock: "yes", baseline: nil)
    text = Rails.root.join("../tf-config/modules/cloud-init/templates/test-boot.sh.tftpl").read
    values = { "reach" => "", "disk_gb" => "20", "agent_version" => "0.4.2", "baseline" => baseline ? "yes" : "" }
    script = values.reduce(text) { |left, (name, value)| left.gsub(/(?<!\$)\$\{#{name}\}/, value) }.gsub("$${", "${").gsub("/root/", "#{dir}/")
    dir.join("said.json").write(cloud_init.last.to_json)
    tool "vmware-rpctool", %(echo "$1" >> "#{dir}/reported")
    tool "cloud-init", %([ "$2" = --wait ] && exit #{cloud_init.first}; cat "#{dir}/said.json")
    tool "df", "echo 1K-blocks; echo 20500000"
    tool "timedatectl", "echo #{clock}"
    tool "timeout", %(shift 3; exec "$@")
    tool "fleet-verify.sh", agent ? %(echo first; echo "#{agent}" >&2; exit 1) : "exit 0"
    dir.join("check-baseline.py").write(baseline.to_s)
    out, status = Open3.capture2e({ "PATH" => "#{dir}:#{ENV['PATH']}" }, "/bin/sh", "-c", script)
    expect([ status.success?, out ]).to eq([ true, "" ])
    dir.join("reported").readlines(chomp: true).map { JSON.parse(_1.delete_prefix("info-set guestinfo.opworks.test ")) }.last.except("started")
  end

  it "reports every gate" do
    expect(reported).to eq("cloud_init" => "ok", "disk" => "ok", "agent" => "ok")
    expect(reported(baseline: "print('ok')")).to eq("cloud_init" => "ok", "disk" => "ok", "agent" => "ok", "baseline" => "ok")
  end

  it "reports what differs from the baseline, and the other gates whatever becomes of that check" do
    expect(reported(baseline: %(print("first"); print('snapd installed; "x"'); exit(1)))).to include("disk" => "ok", "baseline" => "snapd installed; x")
    expect(reported(baseline: "raise KeyError('apt')")).to include("agent" => "ok", "baseline" => "KeyError: 'apt'")
    expect(reported(baseline: "pass")).to include("agent" => "ok", "baseline" => "the check ended with status 0, and said: nothing")
    expect(reported(baseline: "print('ok'); exit(3)")).to include("baseline" => "the check ended with status 3, and said: ok")
    expect(reported(baseline: "print('snapd installed'); print('ok')")).to include("baseline" => "the check ended with status 0, and said: snapd installed ok")
  end

  it "passes cloud-init's warnings on, and fails its errors" do
    said = { "status" => "done", "extended_status" => "degraded done", "errors" => [], "recoverable_errors" => { "DEPRECATED" => [ "a \"key\" is old", "so is b" ], "WARNING" => [ "c" ] } }
    expect(reported(cloud_init: [ 2, said ])).to include("cloud_init" => "ok", "warnings" => "a key is old; so is b; c")
    expect(reported(cloud_init: [ 2, [] ])).to include("cloud_init" => "ok", "warnings" => "it gave no reason")
    expect(reported(cloud_init: [ 1, { "errors" => [ "no network", "no users" ] } ])).to include("cloud_init" => "cloud-init failed: no network; no users")
    expect(reported(cloud_init: [ 1, {} ])).to include("cloud_init" => "cloud-init failed: no error given")
  end

  it "says to check the time source when the release can't be verified and nothing has set the clock (OQ-13)" do
    expect(reported(agent: "curl: (60) certificate is not yet valid", clock: "no")).to include("agent" => "the clock isn't set by its time source yet, so check that first: curl: (60) certificate is not yet valid")
    expect(reported(agent: "no such release")).to include("agent" => "no such release")
    expect(reported(clock: "no")).to include("agent" => "ok")
  end
end
