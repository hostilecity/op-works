require "rails_helper"
require "rake"

# bin/rails vms:drop_fleet_agent (FLEET-AGENT-VAR-CLEANUP): the seven instance files that still set fleet_agent,
# rendered again by the console without it, and nothing else changed.
RSpec.describe "vms:drop_fleet_agent" do
  before(:all) { Rails.application.load_tasks if Rake::Task.tasks.none? { _1.name == "vms:drop_fleet_agent" } }

  let(:root) { Pathname(Dir.mktmpdir) }
  let(:files) { SevenVms.paths }
  let(:actor) { ChangeRequest.requested_by(create(:operator)) }

  def recorded(file_values) = { "name" => nil, "guest_id" => "debian11_64Guest", "dns_zone" => "hostilecity.net", "disk_label" => "Hard disk 1" }.merge(file_values)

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

  # A file's lines with runs of spaces squeezed, so a diff shows what changed beyond alignment.
  def squeezed(text) = text.lines.map { _1.squeeze(" ") }

  before do
    root.join("tf-config").mkpath
    files.each { root.join(_1).tap { |path| path.dirname.mkpath }.write(SevenVms.content(_1)) }
    SevenVms::VALUES.each do |(legacy, name), file_values|
      Instance.create!(tenant: "legacy/#{legacy}", name:, address: "module.#{name}", in_git: true, in_state: true, observed_at: Time.current,
                       file_values: recorded(file_values).merge("name" => name))
    end
  end

  after { FileUtils.rm_rf(root) }

  def run
    saved = ENV.fetch("ROOT", nil)
    ENV["ROOT"] = root.to_s
    output = StringIO.new
    stdout, $stdout = $stdout, output
    Rake::Task["vms:drop_fleet_agent"].tap(&:reenable).invoke
    output.string
  ensure
    $stdout = stdout
    ENV["ROOT"] = saved
  end

  def refused(message) = expect { run }.to raise_error(SystemExit).and output(message).to_stderr

  def fleet_file = root.join("tf-config/projects/fleet/instance_fleet.tf")

  it "writes the seven files as the console renders them from their values, each differing only in its fleet_agent line and checksum" do
    expect(files.size).to eq(7)
    expect(run.lines.map(&:chomp)).to match_array(files.map { "Wrote #{_1}." } + [ "Took fleet_agent out of 0 recorded changes and 7 instances' recorded values." ])
    expect(Instance.pluck(:file_values)).to all(satisfy { !_1.key?("fleet_agent") })
    files.each do |path|
      written = root.join(path).read
      expect(written).not_to include("fleet_agent")
      expect(Generated::Header.state(written)).to eq(:intact)
      old, new = squeezed(SevenVms.content(path)), squeezed(written)
      expect(new - old).to match([ /\A# checksum/ ])
      expect(old - new).to match([ /\A# checksum/, /\A fleet_agent = (true|false)\n\z/ ])
    end
    expect(fleet_file.read).to eq(Generated::Header.wrap(FLEET))
    expect(run).to eq("Nothing to rewrite.\n")
  end

  it "rewrites a file whose recorded values lost the line already, as on a second run before the merge, from the line the file sets" do
    Instance.find_each { _1.update_columns(file_values: _1.file_values.except("fleet_agent")) }
    expect(run).to include("Wrote tf-config/projects/fleet/instance_fleet.tf.", "Wrote tf-config/projects/fleet/instance_sandbox.tf.")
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

  it "takes fleet_agent out of every change recorded with it, once, and leaves other kinds alone" do
    old = recorded("name" => "stg-fleet", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "fleet_agent" => false)
    request = ChangeRequest.create!(root: "legacy/fleet", title: "Resize stg-fleet", kind: "resize", state: "applied", files: [ { "write" => old } ], **actor)
    newer = ChangeRequest.create!(root: "legacy/fleet", title: "Resize web", kind: "resize", state: "applied", files: [ { "write" => old.except("fleet_agent").merge("name" => "web") } ], **actor)
    retire = ChangeRequest.create!(root: "legacy/fleet", title: "Retire gone", kind: "retire", state: "applied", files: [ { "delete" => "tf-config/projects/fleet/instance_gone.tf" } ], **actor)
    expect(run).to include("Took fleet_agent out of 1 recorded changes and 7 instances' recorded values.")
    expect(request.reload.files).to eq([ { "write" => old.except("fleet_agent") } ])
    expect(request.file_operations.sole.last.body).not_to include("fleet_agent")
    expect(newer.reload.files.sole["write"]).to eq(old.except("fleet_agent").merge("name" => "web"))
    expect(retire.reload.files).to eq([ { "delete" => "tf-config/projects/fleet/instance_gone.tf" } ])
    expect(run).to eq("Nothing to rewrite.\n") # idempotent
  end

  it "needs ROOT where the console has no checkout around it, as in its image" do
    root.join("tf-config").rmtree
    refused(/has no tf-config\/: pass ROOT=<a checkout of op-works>/)
  end

  it "refuses while a change of an instance file is open, since its pull request sets fleet_agent" do
    open = ChangeRequest.create!(root: "legacy/fleet", title: "Resize sandbox", kind: "resize", state: "waiting_for_approval",
                                 files: [ { "write" => Instance.find_by!(name: "sandbox").file_values } ], **actor)
    refused(/Refused: Change ##{open.id} \(Resize sandbox\) is open, and its pull request sets fleet_agent: finish or close it first/)
    expect(fleet_file.read).to eq(SevenVms.content("tf-config/projects/fleet/instance_fleet.tf"))
    expect(Instance.find_by!(name: "fleet").file_values).to include("fleet_agent" => true)
  end

  it "writes nothing unless every file can be rewritten, and says why" do
    lb = root.join("tf-config/projects/platform/instance_lb.tf")
    instance = Instance.find_by!(name: "lb")
    instance.update!(file_values: instance.file_values.except("disk_label"))
    lb.write(Generated::InstanceFile.new(tenant: "legacy/platform", **instance.file_values.symbolize_keys).content) # the form from before VM-ONE-SHAPE
    refused(/instance_lb.tf is in a form from before VM-DNS-ZONE or VM-ONE-SHAPE: convert it first/)
    expect(fleet_file.read).to eq(SevenVms.content("tf-config/projects/fleet/instance_fleet.tf"))
    expect(Instance.find_by!(name: "fleet").file_values).to include("fleet_agent" => true)

    lb.write(SevenVms.content("tf-config/projects/platform/instance_lb.tf").sub("memory      = 1024", "memory      = 2048"))
    instance.update!(file_values: instance.file_values.merge("disk_label" => "Hard disk 1"))
    refused(/instance_lb.tf isn't the file the console generated from its last values: not rewriting it/)
    instance.update!(file_values: nil) # hand-written
    refused(/instance_lb.tf has no values the console generated it from: plan platform \(Legacy\) first/)
    lb.delete
    File.symlink("/tmp/elsewhere.tf", lb)
    refused(/instance_lb.tf is a symlink/)
  end
end
