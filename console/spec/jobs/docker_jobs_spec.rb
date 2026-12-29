require "rails_helper"

# The Docker tab's read and image clean-up (SERVICE-TABS-DOCKER), against stand-ins for git, ansible-inventory and
# ansible-playbook, which answer as the plays would. No instance or registry is reached.
RSpec.describe "Docker runs" do # rubocop:disable RSpec/DescribeClass
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:host) { "web-1.example.net" }
  let!(:web) { docker_instance! }
  let(:digest) { "sha256:#{'a' * 64}" }

  def answer(marker, report, recap: "ok=2 changed=0 unreachable=0 failed=0")
    items = report ? "ok: [#{host}] => {\n    \"msg\": #{"#{marker} #{report.to_json}".to_json}\n}\n" : ""
    fake.join("out").write("#{items}PLAY RECAP ****\n#{host} : #{recap}\n")
  end

  def perform(job_type)
    run = Runs.start!(job_type:, parameters: { tenant: "legacy/fleet", instance: "web-1" }, actor: operator)
    Runs.job_classes.fetch(job_type).perform_now(run.id)
    run.reload
  end

  def container(name, **more)
    { "name" => name, "kind" => "app", "tier" => 1, "state" => "running", "health" => "healthy", "since" => "2026-12-21T10:00:00.123Z", "restarts" => 0, "image" => "ghcr.io/example/shop:1", "digests" => [ digest ],
      "ports" => [ { "port" => 443, "local" => false } ], "starts_itself" => true, "long_lived" => true, "looks_up_names" => true, "image_id" => "x" }.merge(more.stringify_keys)
  end

  def report(containers = [ container("shop-web-1") ])
    { "active" => true, "version" => "28.5.1", "containers" => containers, "disk" => { "Images" => { "bytes" => 6_800_000_000, "freed" => 4_100_000_000 }, "Build Cache" => { "bytes" => 5, "freed" => 5 }, "Other" => { "bytes" => 1 } },
      "unused" => [ { "name" => "postgres:17, older", "bytes" => 438 }, { "name" => "<script>", "bytes" => 1 } ], "unused_count" => 2 }
  end

  before do
    docker_access!(actor: operator)
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { host => { "instance_tenant" => "legacy/fleet", "instance_name" => "web-1" } } } }.to_json)
    playbook = %(echo "$@" >> "#{fake}/plays"; if [ "$ANSIBLE_DISPLAY_OK_HOSTS" = True ]; then cat "#{fake}/out"; else grep -v '"msg":' "#{fake}/out"; fi)
    { "git" => %{case "$1" in clone) mkdir -p "$8/ansible" ;; rev-parse) echo "#{'a' * 40}" ;; esac},
      "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => playbook }.each do |tool, body|
      fake.join(tool).write("#!/bin/sh\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    [ Runs::DockerReadJob, Runs::DockerPruneJob ].each do |job|
      stub_const("#{job}::WORKSPACES", -> { workspaces.join("runs") })
      stub_const("#{job}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    end
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  describe "the read" do
    before { allow_any_instance_of(Runs::ImageTags).to receive(:newer?).and_return(nil) }

    it "keeps only the fields the tab shows, each checked" do
      answer("OP_WORKS_DOCKER", report([ container("shop-web-1", env: [ "A=b" ], state: "running"), container("$(x)"), container("odd", kind: "x", state: "x", health: "x", since: "0001-01-01T00:00:00Z", image: "a b") ]))
      expect(perform("docker_read")).to have_attributes(state: "succeeded", summary: "1 of 2 containers running.")
      read = DockerRead.for(web)
      expect(read).to have_attributes(state: "running", version: "28.5.1", freed: 4_100_000_000, disk: { "images" => 6_800_000_000, "cache" => 5 }, unused: [ { "name" => "postgres:17, older", "bytes" => 438 } ], unused_count: 2)
      expect(read.found.to_json).not_to match(/env|A=b|image_id|digests/)
      expect(read.containers.last).to have_attributes(name: "odd", kind: "other", state: nil, health: nil, since: nil, image: nil)
    end

    it "keeps the last one when it can't be reached or fails, and says when Docker is down" do
      answer("OP_WORKS_DOCKER", report)
      perform("docker_read")
      answer("OP_WORKS_DOCKER", nil, recap: "ok=0 changed=0 unreachable=1 failed=0")
      expect(perform("docker_read")).to have_attributes(state: "failed", summary: "web-1 can't be reached.")
      expect(DockerRead.for(web)).to have_attributes(state: "unreachable", containers: be_one)
      answer("OP_WORKS_DOCKER", { "error" => "The script stopped (exit 1)" })
      perform("docker_read")
      expect(DockerRead.for(web)).to have_attributes(state: "failed", containers: be_one)
      answer("OP_WORKS_DOCKER", { "active" => false, "state" => "failed" })
      expect(perform("docker_read")).to have_attributes(state: "succeeded", summary: "Docker isn't running on web-1.")
      expect(DockerRead.for(web).state).to eq("down")
    end

    # Kamal keeps an app's old containers after each deploy.
    def many = (1..40).map { |n| container("shop-web-#{format('%040x', n)}", image: "ghcr.io/example/shop:#{format('%040x', n)}", state: n == 1 ? "running" : "exited") }

    it "reads forty containers, which it prints in one line, and keeps that line no longer than it needs it" do
      answer("OP_WORKS_DOCKER", report(many))
      expect(fake.join("out").read.lines.map(&:length).max).to be > 4 * RunLog::MAX_LINE
      run = perform("docker_read")
      expect(run).to have_attributes(state: "succeeded", summary: "1 of 40 containers running.")
      expect(DockerRead.for(web).containers.map(&:name)).to eq(many.map { _1["name"] })
      expect(run.log_lines.map { _1.text.length }.max).to eq(RunLog::MAX_LINE + 1)
    end

    it "says that a report is too long where it is" do
      stub_const("RunLog::MAX_REPORT", 10_000)
      answer("OP_WORKS_DOCKER", report(many))
      run = perform("docker_read")
      expect(run).to have_attributes(state: "failed", failed_because: "web-1's Docker report is too long to read.")
      expect(DockerRead.for(web).state).to eq("failed")
    end

    it "takes a report it can't read for a failed one, and a cancelled run for no finding" do
      fake.join("out").write("ok: [#{host}] => {\n    \"msg\": \"OP_WORKS_DOCKER [\"\n}\nPLAY RECAP ****\n#{host} : ok=2 changed=0 unreachable=0 failed=0\n")
      expect(perform("docker_read").log_lines.last.text).to eq("Failed: The play reported nothing the console can read.")
      expect(DockerRead.for(web).state).to eq("failed")
      DockerRead.delete_all
      allow_any_instance_of(Runs::DockerReadJob).to receive(:docker_report).and_raise(Runs::Ended)
      perform("docker_read")
      expect(DockerRead.for(web)).to be_nil
    end
  end

  describe Runs::ImageTags do
    let(:there) { "sha256:#{'b' * 64}" }
    let(:store) { ActiveSupport::Cache::MemoryStore.new }

    before do
      allow(Rails).to receive(:cache).and_return(store)
      stub_request(:get, "https://auth.docker.io/token?service=registry.docker.io&scope=repository:library/postgres:pull").to_return(body: { token: "anonymous" }.to_json)
      stub_request(:head, "https://registry-1.docker.io/v2/library/postgres/manifests/17").with(headers: { "Authorization" => "Bearer anonymous" }).to_return(headers: { "Docker-Content-Digest" => there })
    end

    it "compares the tag's digest with the instance's, by a HEAD, which is no pull, once a day for each image" do
      expect(described_class.new.newer?("postgres:17", [ digest ])).to be(true)
      expect(described_class.new.newer?("postgres:17", [ digest ])).to be(true) # another instance with the same build
      expect(a_request(:head, /registry-1/)).to have_been_made.once
      expect(a_request(:get, /registry-1/)).not_to have_been_made
      travel(25.hours) { described_class.new.newer?("postgres:17", [ digest ]) }
      expect(a_request(:head, /registry-1/)).to have_been_made.twice
    end

    it "asks again once the instance has another build, so an update made today isn't said to be missing" do
      kept = "sha256:#{'c' * 64}"
      stub_request(:head, "https://registry-1.docker.io/v2/library/postgres/manifests/17").to_return({ headers: { "Docker-Content-Digest" => kept } }, { headers: { "Docker-Content-Digest" => there } })
      expect(described_class.new.newer?("postgres:17", [ digest ])).to be(true)
      expect(described_class.new.newer?("postgres:17", [ there ])).to be(false) # published and pulled since
    end

    it "takes only a well-formed digest" do
      [ nil, "", "sha256:abc", "md5:#{'b' * 32}", "sha256:#{'b' * 64}x", "x sha256:#{'b' * 64}", "sha256:#{'B' * 63}g" ].each_with_index do |said, i|
        stub_request(:head, "https://registry-1.docker.io/v2/library/postgres/manifests/17").to_return(headers: { "Docker-Content-Digest" => said }.compact)
        expect(described_class.new.newer?("postgres:17", [ "sha256:#{i.to_s * 64}" ])).to be_nil
      end
    end

    it "says nothing when it can't know, and never asks a host that an image's name chooses" do
      tags = described_class.new
      expect([ [ "postgres:17", [] ], [ "registry.lan:5000/shop:1", [ digest ] ], [ "localhost/shop:1", [ digest ] ], [ "169.254.169.254/x:1", [ digest ] ], [ "a/../b:1", [ digest ] ] ].map { tags.newer?(*_1) }).to all(be_nil)
      stub_request(:get, "https://ghcr.io/token?service=ghcr.io&scope=repository:example/private:pull").to_return(status: 403, body: "{}")
      expect(tags.newer?("ghcr.io/example/private:1", [ digest ])).to be_nil
      stub_request(:get, "https://auth.docker.io/token?service=registry.docker.io&scope=repository:library/redis:pull").to_timeout
      2.times { expect(tags.newer?("redis:7", [ digest ])).to be_nil } # nor is it asked again the same day
      expect(a_request(:get, /redis/)).to have_been_made.once
    end
  end

  describe "the clean-up" do
    it "says what it removed and freed, and reads what is left" do
      answer("OP_WORKS_DOCKER_PRUNE", { "removed" => 9, "bytes" => 4_100_000_000 })
      expect(perform("docker_prune")).to have_attributes(state: "succeeded", summary: "9 images removed. 4.1 GB freed.")
      expect(Run.where(job_type: "docker_read").count).to eq(1)
      answer("OP_WORKS_DOCKER_PRUNE", { "removed" => 0, "bytes" => 0 })
      expect(perform("docker_prune").summary).to eq("No unused images were left.")
    end

    it "removes nothing while a GitHub job runs, on the console's own instance, or without Docker there" do
      answer("OP_WORKS_DOCKER_PRUNE", { "busy" => true })
      expect(perform("docker_prune")).to have_attributes(state: "failed", failure_reason: "refused", summary: "A GitHub job is running on web-1. Nothing was removed.")
      answer("OP_WORKS_DOCKER_PRUNE", { "error" => "Docker isn't running" })
      expect(perform("docker_prune").summary).to eq("Docker isn't running.")
      fake.join("plays").delete
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      expect(perform("docker_prune")).to have_attributes(state: "failed", summary: "web-1 runs this console: removing images could break its deploy. Nothing was removed.")
      expect(fake.join("plays")).not_to exist
    end
  end
end
