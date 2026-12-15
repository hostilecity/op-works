require "rails_helper"
require "rake"

# bin/rails tenants:convert_dns_zone (VM-DNS-ZONE, ADR 0023 point 6): the seven instance files from before it, rendered
# again by the console with their zone, and nothing else changed.
RSpec.describe "tenants:convert_dns_zone" do
  before(:all) { Rails.application.load_tasks if Rake::Task.tasks.none? { _1.name == "tenants:convert_dns_zone" } }

  let(:repo) { Rails.root.join("..") }
  let(:root) { Pathname(Dir.mktmpdir) }
  let(:zone_id) { "ed3652d139200623d4f5f5aaad0d46bf" }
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

  # A file as main had it before: the zone a variable, with the checksum of that body.
  def before_conversion(path)
    body = repo.join(path).read.lines.drop(4).join # the header's three lines and a blank one
    Generated::Header.wrap(body.sub(%(  dns_zone    = "hostilecity.net"\n), "  zone_id     = var.cloudflare_zone_id\n"))
  end

  before do
    root.join("tf-config").mkpath
    root.join("tf-config/shared.tfvars").write(%(# The hostilecity.net zone\ncloudflare_zone_id = "#{zone_id}"\n\nadmin_ssh_public_keys = []\n))
    files.each { root.join(_1).tap { |path| path.dirname.mkpath }.write(before_conversion(_1)) }
    values.each do |(legacy, name), file_values|
      Instance.create!(tenant: "legacy/#{legacy}", name:, address: "module.#{name}", in_git: true, in_state: true, observed_at: Time.current,
                       file_values: { "name" => name, "guest_id" => "debian11_64Guest", "disk_label" => "Hard disk 1" }.merge(file_values))
    end
    cloudflare_checked!("hostilecity.net", "getshadetree.com", ids: { "hostilecity.net" => zone_id, "getshadetree.com" => "f" * 32 })
  end

  after { FileUtils.rm_rf(root) }

  def run
    saved = ENV.fetch("ROOT", nil)
    ENV["ROOT"] = root.to_s
    output = StringIO.new
    stdout, $stdout = $stdout, output
    Rake::Task["tenants:convert_dns_zone"].tap(&:reenable).invoke
    output.string
  ensure
    $stdout = stdout
    ENV["ROOT"] = saved
  end

  it "writes the seven files as main has them now, each differing from before only in its zone line" do
    expect(files.size).to eq(7)
    expect(run.lines.map(&:chomp)).to match_array(files.map { "Wrote #{_1}." } + [ "Gave 0 recorded changes and 7 instances' recorded values the zone hostilecity.net." ])
    expect(Instance.pluck(:file_values).map { _1["dns_zone"] }.uniq).to eq([ "hostilecity.net" ])
    files.each do |path|
      expect(root.join(path).read).to eq(repo.join(path).read), path
      changed = before_conversion(path).lines.zip(root.join(path).read.lines).reject { _1 == _2 }
      expect(changed.map { |old, new| [ old[/\A# checksum|\A  zone_id/], new[/\A# checksum|\A  dns_zone/] ] }).to eq([ [ "# checksum", "# checksum" ], [ "  zone_id", "  dns_zone" ] ])
    end
    expect(run).to eq("Nothing to convert.\n")
  end

  it "keeps a zone the values already have, and takes values from the last merged change" do
    instance = Instance.find_by!(name: "sandbox")
    path = root.join("tf-config/projects/fleet/instance_sandbox.tf")
    instance.update!(file_values: instance.file_values.merge("dns_zone" => "getshadetree.com"), observed_at: 1.day.ago)
    change = ChangeRequest.create!(root: "legacy/fleet", title: "Resize sandbox in fleet (Legacy)", kind: "resize", state: "applied", merge_sha: "c" * 40, merged_at: Time.current,
                                   files: [ { "write" => instance.file_values.merge("memory_mb" => 4096) } ], **ChangeRequest.requested_by(create(:operator)))
    path.write(Generated::InstanceFile.new(tenant: "legacy/fleet", **change.files.first["write"].symbolize_keys).content)
    output = run
    expect(output).to include("Wrote tf-config/projects/fleet/instance_fleet.tf.")
    expect(output).not_to include("instance_sandbox") # already in the form its last values give
    expect(path.read).to include(%(dns_zone    = "getshadetree.com"), "memory      = 4096")
  end

  it "gives every change recorded without a zone the zone, once, and leaves other kinds alone (review of #243)" do
    actor = ChangeRequest.requested_by(create(:operator))
    old = { "name" => "stg-fleet", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest",
            "image_ovf" => "/rails/storage/images/d.ova" }
    request = ChangeRequest.create!(root: "legacy/fleet", title: "Request stg-fleet in fleet (Legacy)", state: "applied", files: [ { "write" => old } ], **actor)
    zoned = ChangeRequest.create!(root: "legacy/fleet", title: "Request web in fleet (Legacy)", state: "applied", files: [ { "write" => old.merge("name" => "web", "dns_zone" => "getshadetree.com") } ], **actor)
    retire = ChangeRequest.create!(root: "legacy/fleet", title: "Retire old in fleet (Legacy)", kind: "retire", state: "applied", files: [ { "delete" => "tf-config/projects/fleet/instance_old.tf" } ], **actor)
    expect(run).to include("Gave 1 recorded changes and 7 instances' recorded values the zone hostilecity.net.")
    expect(request.reload.files).to eq([ { "write" => old.merge("dns_zone" => "hostilecity.net") } ])
    expect(request.file_operations.sole.last.body).to include(%(dns_zone    = "hostilecity.net"))
    expect(zoned.reload.files.first.dig("write", "dns_zone")).to eq("getshadetree.com")
    expect(retire.reload.files).to eq([ { "delete" => "tf-config/projects/fleet/instance_old.tf" } ])
    expect(run).to eq("Nothing to convert.\n") # idempotent
  end

  it "converts a new tenant's written root too, finding each VM by its tenant's key (TENANT-RENAME)" do
    new_tenant!("web", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", root_written: true)
    api = { "name" => "api", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "fleet_agent" => false }
    Instance.create!(tenant: "web", name: "api", address: "module.api", in_git: true, in_state: true, observed_at: Time.current, file_values: api)
    path = root.join("tf-config/tenants/web/instance_api.tf").tap { _1.dirname.mkpath }
    path.write(Generated::InstanceFile.new(tenant: "web", **api.symbolize_keys).content)
    expect(run).to include("Wrote tf-config/tenants/web/instance_api.tf.", "Gave 0 recorded changes and 8 instances' recorded values the zone hostilecity.net.")
    expect(path.read).to include(%(dns_zone    = "hostilecity.net"))
    expect(Instance.find_by!(tenant: "web", name: "api").file_values["dns_zone"]).to eq("hostilecity.net")
  end

  it "after the merge, takes the zone the converted files all name, since shared.tfvars no longer has its ID" do
    run
    root.join("tf-config/shared.tfvars").write("admin_ssh_public_keys = []\n")
    Instance.find_by!(name: "lb").update_columns(file_values: values[%w[platform lb]].merge("name" => "lb", "guest_id" => "debian11_64Guest", "disk_label" => "Hard disk 1"))
    expect(run).to eq("Gave 0 recorded changes and 1 instances' recorded values the zone hostilecity.net.\n")
    root.join("tf-config/projects/platform/instance_lb.tf").write(before_conversion("tf-config/projects/platform/instance_lb.tf"))
    expect { run }.to raise_error(SystemExit).and output(/the instance files don't all name one zone: run this on a checkout from before the conversion/).to_stderr
  end

  it "needs ROOT where the console has no checkout around it, as in its image" do
    root.join("tf-config").rmtree
    expect { run }.to raise_error(SystemExit).and output(/has no tf-config\/: pass ROOT=<a checkout of op-works>/).to_stderr
  end

  it "writes nothing unless every file can be converted, and says why" do
    refused = ->(message) { expect { run }.to raise_error(SystemExit).and output(message).to_stderr }
    lb = root.join("tf-config/projects/platform/instance_lb.tf")
    lb.write(lb.read.sub("memory      = 1024", "memory      = 2048"))
    refused.(/Refused: tf-config\/projects\/platform\/instance_lb.tf isn't the file the console generated from its last values/)
    expect(root.join("tf-config/projects/fleet/instance_fleet.tf").read).to eq(before_conversion("tf-config/projects/fleet/instance_fleet.tf"))

    Instance.find_by!(name: "lb").update!(file_values: nil) # hand-written
    refused.(/instance_lb.tf has no values the console generated it from: convert it by hand, or plan platform \(Legacy\) first/)
    lb.delete
    File.symlink("/tmp/elsewhere.tf", lb)
    refused.(/instance_lb.tf is a symlink/)
    lb.delete

    Integration.for("cloudflare").update_columns(check_results: [])
    refused.(/The Cloudflare integration's last passing check didn't reach zone #{zone_id}/)
    root.join("tf-config/shared.tfvars").write("admin_ssh_public_keys = []\n")
    refused.(/names no cloudflare_zone_id, and the instance files don't all name one zone/)
    root.join("tf-config/shared.tfvars").delete
    refused.(/names no cloudflare_zone_id/)
  end
end
