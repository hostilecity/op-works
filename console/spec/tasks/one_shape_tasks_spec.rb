require "rails_helper"
require "rake"

# bin/rails vms:convert_one_shape (VM-ONE-SHAPE, ADR 0023 point 9): the seven instance files from before it, rendered
# again by the console in the one VM shape with the label state holds, and nothing else changed.
RSpec.describe "vms:convert_one_shape" do
  before(:all) { Rails.application.load_tasks if Rake::Task.tasks.none? { _1.name == "vms:convert_one_shape" } }

  let(:repo) { Rails.root.join("..") }
  let(:root) { Pathname(Dir.mktmpdir) }
  let(:files) { Tenants::Roots.vm.flat_map { repo.join(Tenants::Roots.path(_1)).glob("instance_*.tf") }.map { _1.relative_path_from(repo).to_s }.sort }
  let(:values) do
    {
      %w[fleet fleet] => { "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "fleet_agent" => true },
      %w[fleet sandbox] => { "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 23, "fleet_agent" => false }, # resized since (change #4)
      %w[homealert security] => { "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "fleet_agent" => true },
      %w[platform console] => { "network" => "protected", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 60, "fleet_agent" => true },
      %w[platform lb] => { "network" => "protected", "num_cpus" => 1, "memory_mb" => 1024, "disk_gb" => 20, "dns_name" => "lb", "fleet_agent" => false },
      %w[shadetree shadetree] => { "network" => "public", "num_cpus" => 1, "memory_mb" => 4096, "disk_gb" => 40, "fleet_agent" => false },
      %w[shadetree stg-shadetree] => { "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "fleet_agent" => false }
    }
  end
  let(:actor) { ChangeRequest.requested_by(create(:operator)) }

  # A file as main had it before: modules/vm/imported, no disk_label, with the checksum of that body.
  def before_conversion(path)
    body = repo.join(path).read.lines.drop(4).join # the header's three lines and a blank one
    Generated::Header.wrap(body.sub(%(source = "../../modules/vm"\n), %(source = "../../modules/vm/imported"\n)).sub(%(  disk_label  = "Hard disk 1"\n), ""))
  end

  before do
    root.join("tf-config").mkpath
    files.each { root.join(_1).tap { |path| path.dirname.mkpath }.write(before_conversion(_1)) }
    values.each do |(legacy, name), file_values|
      Instance.create!(tenant: "legacy/#{legacy}", name:, address: "module.#{name}", in_git: true, in_state: true, observed_at: Time.current, disk_label: "Hard disk 1", disk_count: 1,
                       disk_gb: file_values["disk_gb"],
                       file_values: { "name" => name, "guest_id" => "debian11_64Guest", "dns_zone" => "hostilecity.net" }.merge(file_values))
    end
  end

  after { FileUtils.rm_rf(root) }

  def run
    saved = ENV.fetch("ROOT", nil)
    ENV["ROOT"] = root.to_s
    output = StringIO.new
    stdout, $stdout = $stdout, output
    Rake::Task["vms:convert_one_shape"].tap(&:reenable).invoke
    output.string
  ensure
    $stdout = stdout
    ENV["ROOT"] = saved
  end

  def refused(message) = expect { run }.to raise_error(SystemExit).and output(message).to_stderr

  it "writes the seven files as main has them now, each differing from before only in its source and disk label" do
    expect(files.size).to eq(7)
    expect(run.lines.map(&:chomp)).to match_array(files.map { "Wrote #{_1}." } + [ "Gave 0 recorded changes and 7 instances' recorded values a disk label." ])
    expect(Instance.pluck(:file_values).map { _1["disk_label"] }.uniq).to eq([ "Hard disk 1" ])
    files.each do |path|
      expect(root.join(path).read).to eq(repo.join(path).read), path
      old, new = before_conversion(path).lines, root.join(path).read.lines
      expect(new - old).to match([ /\A# checksum/, %(  source = "../../modules/vm"\n), %(  disk_label  = "Hard disk 1"\n) ])
      expect(old - new).to match([ /\A# checksum/, %(  source = "../../modules/vm/imported"\n) ])
    end
    expect(run).to eq("Nothing to convert.\n")
  end

  it "labels a VM the console created disk0, keeping its image, and converts a new tenant's root too" do
    new_tenant!("web", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", root_written: true)
    api = { "name" => "api", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "hostilecity.net",
            "fleet_agent" => false, "image_ovf" => "/rails/storage/images/d.ova" }
    Instance.create!(tenant: "web", name: "api", address: "module.api", in_git: true, in_state: true, observed_at: Time.current, file_values: api, disk_label: "disk0", disk_count: 1,
                     disk_gb: 20)
    path = root.join("tf-config/tenants/web/instance_api.tf").tap { _1.dirname.mkpath }
    path.write(Generated::InstanceFile.new(tenant: "web", **api.symbolize_keys).content)
    expect(run).to include("Wrote tf-config/tenants/web/instance_api.tf.", "Gave 0 recorded changes and 8 instances' recorded values a disk label.")
    expect(path.read).to include(%(  source = "../../modules/vm"\n), %(  disk_label  = "disk0"\n), %(  ovf_path    = "/rails/storage/images/d.ova"\n), %(module "api_cloud_init"))
    expect(Instance.find_by!(name: "api").file_values["disk_label"]).to eq("disk0")
  end

  it "gives every change recorded without a label the one its module gave it, once, and leaves other kinds alone" do
    old = { "name" => "stg-fleet", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "hostilecity.net",
            "image_ovf" => "/rails/storage/images/d.ova" }
    request = ChangeRequest.create!(root: "legacy/fleet", title: "Request stg-fleet", state: "applied", files: [ { "write" => old } ], **actor)
    resize = ChangeRequest.create!(root: "legacy/fleet", title: "Resize old", kind: "resize", state: "applied", files: [ { "write" => old.except("image_ovf").merge("name" => "old") } ], **actor)
    labelled = ChangeRequest.create!(root: "legacy/fleet", title: "Request web", state: "applied", files: [ { "write" => old.merge("name" => "web", "disk_label" => "disk0") } ], **actor)
    retire = ChangeRequest.create!(root: "legacy/fleet", title: "Retire gone", kind: "retire", state: "applied", files: [ { "delete" => "tf-config/projects/fleet/instance_gone.tf" } ], **actor)
    expect(request.file_operations.sole.last).not_to be_writable # before: the old form
    expect(run).to include("Gave 2 recorded changes and 7 instances' recorded values a disk label.")
    expect(request.reload.files).to eq([ { "write" => old.merge("disk_label" => "disk0") } ])
    expect(request.file_operations.sole.last).to be_writable
    expect(resize.reload.files.sole["write"]["disk_label"]).to eq("Hard disk 1")
    expect(resize.file_operations.sole.last.body).to include(%(  source = "../../modules/vm"\n), %(  disk_label  = "Hard disk 1"\n))
    expect(labelled.reload.files.sole["write"]).to eq(old.merge("name" => "web", "disk_label" => "disk0"))
    expect(retire.reload.files).to eq([ { "delete" => "tf-config/projects/fleet/instance_gone.tf" } ])
    expect(run).to eq("Nothing to convert.\n") # idempotent
  end

  it "checks live state even when the values already have a label, as after the merge" do
    expect(run).to include("Gave 0 recorded changes and 7 instances' recorded values a disk label.")
    lb = Instance.find_by!(name: "lb")
    lb.update!(disk_gb: 40)
    refused(/instance_lb.tf: its state's disk is 40 GB, not the 20 GB its values give it/)
    lb.update!(disk_gb: 20, disk_label: "disk0")
    refused(/instance_lb.tf: its state's disk is labelled "disk0", not "Hard disk 1" as its values give it/)
    lb.update!(disk_label: "Hard disk 1", disk_count: nil)
    refused(/instance_lb.tf: its disks are not known; plan platform \(Legacy\) first/)
    lb.update!(disk_count: 1)
    expect(run).to eq("Nothing to convert.\n")
  end

  it "needs ROOT where the console has no checkout around it, as in its image" do
    root.join("tf-config").rmtree
    refused(/has no tf-config\/: pass ROOT=<a checkout of op-works>/)
  end

  it "refuses while a change of an instance file is open, since its pull request has the old form" do
    open = ChangeRequest.create!(root: "legacy/fleet", title: "Resize sandbox", kind: "resize", state: "waiting_for_approval",
                                 files: [ { "write" => Instance.find_by!(name: "sandbox").file_values } ], **actor)
    refused(/Refused: Change ##{open.id} \(Resize sandbox\) is open, and its pull request has the old form: finish or close it first/)
    expect(root.join("tf-config/projects/fleet/instance_fleet.tf").read).to eq(before_conversion("tf-config/projects/fleet/instance_fleet.tf"))
  end

  it "writes nothing unless every file can be converted, and says why" do
    lb = root.join("tf-config/projects/platform/instance_lb.tf")
    instance = Instance.find_by!(name: "lb")
    instance.update!(disk_count: 2)
    refused(/instance_lb.tf: its state holds 2 disks; convert it by hand, in a pull request whose plan shows only moves/)
    expect(root.join("tf-config/projects/fleet/instance_fleet.tf").read).to eq(before_conversion("tf-config/projects/fleet/instance_fleet.tf"))
    instance.update!(disk_count: nil)
    refused(/instance_lb.tf: its disks are not known; plan platform \(Legacy\) first/)
    instance.update!(disk_count: 1, disk_label: "disk0")
    refused(/instance_lb.tf: its state's disk is labelled "disk0", not "Hard disk 1" as its values give it: convert it by hand/)
    instance.update!(disk_label: "Hard disk 1", disk_gb: 30) # the old module ignored the disk: it was grown by hand
    refused(/instance_lb.tf: its state's disk is 30 GB, not the 20 GB its values give it: set the file's disk_gb to state's size first/)
    instance.update!(disk_gb: 20)

    lb.write(lb.read.sub("memory      = 1024", "memory      = 2048"))
    refused(/instance_lb.tf isn't the file the console generated from its last values/)
    instance.update!(file_values: instance.file_values.except("dns_zone"))
    refused(/instance_lb.tf names no DNS zone yet: run bin\/rails tenants:convert_dns_zone first/)
    instance.update!(file_values: nil) # hand-written
    refused(/instance_lb.tf has no values the console generated it from: convert it by hand, or plan platform \(Legacy\) first/)
    lb.delete
    File.symlink("/tmp/elsewhere.tf", lb)
    refused(/instance_lb.tf is a symlink/)
  end
end
