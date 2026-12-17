require "rails_helper"
require "rake"

# bin/rails vms:drop_fleet_agent (FLEET-AGENT-VAR-CLEANUP): the seven instance files that still set fleet_agent,
# rendered again by the console without it, files only; then, with CLEAN_VALUES=1 after the merge, fleet_agent out of
# the values a later render reads, and nothing else changed.
RSpec.describe "vms:drop_fleet_agent" do
  before(:all) { Rails.application.load_tasks if Rake::Task.tasks.none? { _1.name == "vms:drop_fleet_agent" } }

  let(:root) { Pathname(Dir.mktmpdir) }
  let(:files) { SevenVms.paths }
  let(:actor) { ChangeRequest.requested_by(create(:operator)) }
  let(:fleet_path) { "tf-config/projects/fleet/instance_fleet.tf" }
  let(:fleet_file) { root.join(fleet_path) }

  # instance_fleet.tf as the task must write it: main's file without the line, aligned anew by the generator as terraform
  # fmt would (fleet_agent was its longest argument).
  FLEET = <<~HCL.freeze
    module "fleet" {
      source = "../../modules/vm"

      name       = "fleet"
      placement  = module.placement.placement
      network_id = module.placement.network_ids.public
      num_cpus   = 1
      memory     = 2048
      disk_gb    = 20
      disk_label = "Hard disk 1"
      guest_id   = "debian11_64Guest"
      dns_zone   = "hostilecity.net"
    }

    output "fleet-ipv4" {
      value = module.fleet.ipv4
    }
  HCL

  def recorded(file_values) = { "guest_id" => "debian11_64Guest", "dns_zone" => "hostilecity.net", "disk_label" => "Hard disk 1" }.merge(file_values)

  # A file's lines with runs of spaces squeezed, so a diff shows what changed beyond alignment.
  def squeezed(text) = text.lines.map { _1.squeeze(" ") }

  def file_values = Instance.order(:id).pluck(:file_values)

  before do
    root.join("tf-config").mkpath
    files.each { root.join(_1).tap { |path| path.dirname.mkpath }.write(SevenVms.content(_1)) }
    SevenVms::VALUES.each do |(legacy, name), values|
      Instance.create!(tenant: "legacy/#{legacy}", name:, address: "module.#{name}", in_git: true, in_state: true, observed_at: Time.current,
                       file_values: recorded(values).merge("name" => name))
    end
  end

  after { FileUtils.rm_rf(root) }

  def run(clean: false, at: root)
    saved = [ ENV.fetch("ROOT", nil), ENV.fetch("CLEAN_VALUES", nil) ]
    ENV["ROOT"] = at.to_s
    ENV["CLEAN_VALUES"] = clean ? "1" : nil
    output = StringIO.new
    stdout, $stdout = $stdout, output
    Rake::Task["vms:drop_fleet_agent"].tap(&:reenable).invoke
    output.string
  ensure
    $stdout = stdout
    ENV["ROOT"], ENV["CLEAN_VALUES"] = saved
  end

  def refused(message, **) = expect { run(**) }.to raise_error(SystemExit).and output(message).to_stderr

  def resize!(name, values, merged_at:, state: "applied", merge_sha: "a" * 40)
    ChangeRequest.create!(root: "legacy/fleet", title: "Resize #{name}", kind: "resize", state:, files: [ { "write" => recorded(values).merge("name" => name) } ],
                          merged_at:, merge_sha:, **actor)
  end

  describe "the rewrite" do
    it "writes the seven files as the console renders them from their values, each differing only in its fleet_agent line and checksum, and leaves the database alone" do
      expect(files.size).to eq(7)
      before = file_values
      expect(run.lines.map(&:chomp)).to match_array(files.map { "Wrote #{_1}." })
      expect(file_values).to eq(before)
      files.each do |path|
        written = root.join(path).read
        expect(written).not_to include("fleet_agent")
        expect(Generated::Header.state(written)).to eq(:intact)
        old, new = squeezed(SevenVms.content(path)), squeezed(written)
        expect(new - old).to match([ /\A# checksum/ ])
        expect(old - new).to match([ /\A# checksum/, /\A fleet_agent = (true|false)\n\z/ ])
      end
      expect(fleet_file.read).to eq(Generated::Header.wrap(FLEET))
      expect(run).to eq("Nothing to do.\n")
    end

    it "gives a file with the older second header line the current header" do
      fleet_file.write(SevenVms.content(fleet_path).sub(Generated::Header::LINES.second, Generated::Header::FORMER_LINES.second))
      expect(fleet_file.read).to include(Generated::Header::FORMER_LINES.second)
      expect(run).to include("Wrote #{fleet_path}.")
      expect(fleet_file.read).to eq(Generated::Header.wrap(FLEET))
    end

    it "rewrites a file whose recorded values lost the line already, from the line the file sets" do
      Instance.find_each { _1.update_columns(file_values: _1.file_values.except("fleet_agent")) }
      expect(run).to include("Wrote #{fleet_path}.", "Wrote tf-config/projects/fleet/instance_sandbox.tf.")
      expect(fleet_file.read).to eq(Generated::Header.wrap(FLEET))
    end

    it "leaves a file without the line alone, and a new tenant's root too" do
      new_tenant!("web", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", root_written: true)
      api = { "name" => "api", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "hostilecity.net",
              "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" }
      Instance.create!(tenant: "web", name: "api", address: "module.api", in_git: true, in_state: true, observed_at: Time.current, file_values: api)
      path = root.join("tf-config/tenants/web/instance_api.tf").tap { _1.dirname.mkpath }
      content = Generated::InstanceFile.new(tenant: "web", **api.symbolize_keys).content
      path.write(content)
      expect(run).not_to include("instance_api.tf")
      expect(path.read).to eq(content)
    end

    it "writes nothing unless every file can be rewritten, and says why" do
      lb = root.join("tf-config/projects/platform/instance_lb.tf")
      instance = Instance.find_by!(name: "lb")
      old_form = ->(values) { lb.write(Generated::InstanceFile.new(tenant: "legacy/platform", **values.symbolize_keys).content) }
      instance.update!(file_values: instance.file_values.except("disk_label"))
      old_form.(instance.file_values) # before VM-ONE-SHAPE
      refused(/instance_lb.tf is in a form from before VM-DNS-ZONE or VM-ONE-SHAPE: convert it first/)
      instance.update!(file_values: instance.file_values.except("dns_zone").merge("disk_label" => "Hard disk 1"))
      old_form.(instance.file_values) # before VM-DNS-ZONE
      expect(lb.read).to match(/zone_id +=/)
      refused(/instance_lb.tf is in a form from before VM-DNS-ZONE or VM-ONE-SHAPE: convert it first/)
      expect(fleet_file.read).to eq(SevenVms.content(fleet_path))

      instance.update!(file_values: instance.file_values.merge("dns_zone" => "hostilecity.net"))
      lb.write(SevenVms.content("tf-config/projects/platform/instance_lb.tf").sub("memory      = 1024", "memory      = 2048"))
      refused(/instance_lb.tf isn't the file the console generated from its last values: not rewriting it/)
      instance.update!(file_values: nil) # hand-written
      refused(/instance_lb.tf has no values the console generated it from: plan platform \(Legacy\) first/)
      expect(fleet_file.read).to eq(SevenVms.content(fleet_path))
    end

    it "passes on Writer's refusals" do
      root.join("tf-config/projects/fleet/other.tf").write(%(module "fleet" {\n}\n))
      refused(/A name this file declares for fleet is already declared in tf-config\/projects\/fleet\/other.tf.*start again from a fresh checkout/)
    end
  end

  describe "the clean run" do
    it "takes fleet_agent out of each rewritten instance's values and its last merged change only, once" do
      values = SevenVms::VALUES[%w[fleet fleet]]
      older = resize!("fleet", values, merged_at: 3.days.ago)
      last = resize!("fleet", values, merged_at: 2.days.ago)
      rejected = resize!("fleet", values, merged_at: nil, merge_sha: nil, state: "rejected")
      retire = ChangeRequest.create!(root: "legacy/fleet", title: "Retire gone", kind: "retire", state: "applied", files: [ { "delete" => "tf-config/projects/fleet/instance_gone.tf" } ],
                                     merged_at: 1.day.ago, **actor)
      refused(/instance_fleet.tf still sets fleet_agent: merge the rewrite, then run this on a checkout of the new main/, clean: true)
      expect(file_values).to all(include("fleet_agent"))

      run
      expect(run(clean: true)).to eq("Took fleet_agent out of 7 instances' recorded values and 1 recorded changes.\n")
      expect(file_values).to all(satisfy { !_1.key?("fleet_agent") })
      expect(last.reload.files.sole["write"]).not_to have_key("fleet_agent")
      expect(last.file_operations.sole.last.body).not_to include("fleet_agent")
      [ older, rejected ].each { expect(_1.reload.files.sole["write"]).to include("fleet_agent" => true) }
      expect(retire.reload.files).to eq([ { "delete" => "tf-config/projects/fleet/instance_gone.tf" } ])
      expect(run(clean: true)).to eq("Nothing to do.\n")
    end

    it "cleans a last merged change whose instance's values have lost the line already, as after a refresh" do
      run
      Instance.find_each { _1.update_columns(file_values: _1.file_values.except("fleet_agent")) }
      last = resize!("fleet", SevenVms::VALUES[%w[fleet fleet]], merged_at: 2.days.ago)
      expect(run(clean: true)).to eq("Took fleet_agent out of 0 instances' recorded values and 1 recorded changes.\n")
      expect(last.reload.files.sole["write"]).not_to have_key("fleet_agent")
    end

    it "refuses a file that isn't the console's from its values without the line, cleaning nothing" do
      run
      fleet_file.write(fleet_file.read.sub("memory     = 2048", "memory     = 4096"))
      refused(/instance_fleet.tf isn't the file the console generates from its last values without fleet_agent: plan fleet \(Legacy\), then run this again/, clean: true)
      expect(file_values).to all(include("fleet_agent"))
    end
  end

  it "needs ROOT where the console has no checkout around it, as in its image, and not through a symlink" do
    link = Pathname("#{root}-link")
    File.symlink(root, link)
    refused(/-link is a symlink: pass the checkout's own path/, at: link)
    root.join("tf-config").rmtree
    refused(/has no tf-config\/: pass ROOT=<a checkout of op-works>/)
  ensure
    link&.delete
  end

  it "refuses a symlinked file, or one in a folder linked out of the checkout" do
    elsewhere = Pathname(Dir.mktmpdir)
    fleet_file.delete
    File.symlink(elsewhere.join("instance_fleet.tf"), fleet_file)
    refused(/instance_fleet.tf is a symlink: not writing through it/)
    fleet_file.delete
    platform = root.join("tf-config/projects/platform")
    FileUtils.mv(platform, elsewhere.join("platform"))
    File.symlink(elsewhere.join("platform"), platform)
    refused(/instance_console.tf is outside .*: not writing through it/)
  ensure
    FileUtils.rm_rf(elsewhere)
  end

  it "refuses while a change of an instance file is open, or failed after its merge, since its pull request sets fleet_agent" do
    open = ChangeRequest.create!(root: "legacy/fleet", title: "Resize sandbox", kind: "resize", state: "waiting_for_approval",
                                 files: [ { "write" => Instance.find_by!(name: "sandbox").file_values } ], **actor)
    refused(/Refused: Change ##{open.id} \(Resize sandbox\) is open, and its pull request sets fleet_agent: finish or close it first/)
    open.update_columns(state: "failed", merge_sha: "b" * 40)
    refused(/Refused: Change ##{open.id} \(Resize sandbox\) is open/, clean: true)
    expect(fleet_file.read).to eq(SevenVms.content(fleet_path))
    expect(Instance.find_by!(name: "fleet").file_values).to include("fleet_agent" => true)
  end
end
