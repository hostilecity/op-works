require "rails_helper"
require "open3"

# The image build's network check inside its VM (tf-config/modules/cloud-init's test-boot.sh), run with stand-ins for what
# only a VM has: guestinfo, DNS and the network.
RSpec.describe "the network check's script" do
  let(:dir) { Pathname(Dir.mktmpdir) }

  after { FileUtils.rm_rf(dir) }

  # As Terraform renders the template: its values, then $${ as ${.
  def reported(reach)
    text = Rails.root.join("../tf-config/modules/cloud-init/templates/test-boot.sh.tftpl").read
    script = { "reach" => reach, "disk_gb" => "20", "agent_version" => "" }.reduce(text) { |left, (name, value)| left.gsub(/(?<!\$)\$\{#{name}\}/, value) }.gsub("$${", "${")
    { "vmware-rpctool" => %(echo "$1" >> "#{dir}/reported"), "sleep" => ":",
      "getent" => %(case "$2" in (nowhere.example.net) ;; ([0-9]*) echo "$2 STREAM" ;; (*) echo "10.0.0.$(printf '%s' "$2" | wc -c) STREAM $2" ;; esac),
      # bash -c "</dev/tcp/<address>/<port>": port 80 answers.
      "timeout" => %(echo "$4" >> "#{dir}/tried"; case "$4" in (*/80) exit 0 ;; (*) exit 124 ;; esac) }.each do |tool, body|
      dir.join(tool).write("#!/bin/sh\n#{body}\n")
      dir.join(tool).chmod(0o755)
    end
    out, status = Open3.capture2e({ "PATH" => "#{dir}:#{ENV['PATH']}" }, "/bin/sh", "-c", script)
    expect([ status.success?, out ]).to eq([ true, "" ])
    dir.join("reported").readlines(chomp: true).map { JSON.parse(_1.delete_prefix("info-set guestinfo.opworks.test ")) }
  end

  it "reports each host that can't be reached, and one with no address in DNS, once each was tried three times" do
    expect(reported("192.168.1.10:8800 deb.debian.org:80 nowhere.example.net:80")).to eq([ { "started" => "ok" }, { "started" => "ok", "cloud_init" => "ok", "reach" => "192.168.1.10:8800, nowhere.example.net:80 (no address in DNS)" } ])
    expect(dir.join("tried").readlines(chomp: true)).to eq([ *[ "</dev/tcp/192.168.1.10/8800" ] * 3, "</dev/tcp/10.0.0.14/80" ])
  end

  it "says so when everything is reached" do
    expect(reported("deb.debian.org:80").last).to include("reach" => "ok")
  end
end
