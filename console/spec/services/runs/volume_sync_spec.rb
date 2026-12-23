require "rails_helper"

# The volumes a root's plan found (VOLUME-DISKS part 2): sizes in git, state and vSphere, who attaches each, and the
# volumes file that declares an unattached one, read from main's checkout.
RSpec.describe Runs::VolumeSync do
  let(:operator) { create(:operator) }
  let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", **Run.starter_columns(operator)) }

  def volume(address, path, **found)
    Runs::TerraformPlan::Volume.new(address:, path:, recorded_gb: nil, real_gb: nil, planned_gb: nil, actions: %w[no-op], instance: nil, unit_number: nil, declared_gb: nil, declared_by: nil, **found)
  end

  def sync(*volumes, repo:, now: Time.current)
    described_class.new(run:, tenant: "legacy/fleet", plan: Struct.new(:volumes).new(volumes), now:, repo: Pathname(repo)).call
  end

  it "records each volume in git or state, names the volumes file that holds an unattached one, and marks one gone as removed" do
    Dir.mktmpdir do |repo|
      root = Pathname(repo).join("tf-config/projects/fleet")
      FileUtils.mkdir_p(root)
      root.join("volumes_web-old.tf").write(Generated::VolumesFile.new(tenant: "legacy/fleet", name: "web-old", volumes: [ { "name" => "data", "size_gb" => 50, "path" => "volumes/web-old/data.vmdk" } ]).content)
      root.join("volumes_edited.tf").write(Generated::VolumesFile.new(tenant: "legacy/fleet", name: "edited", volumes: [ { "name" => "logs", "size_gb" => 1, "path" => "volumes/edited/logs.vmdk" } ]).content.sub("size               = 1", "size = 2"))
      root.join("volumes_Bad.tf").write("")
      File.symlink(root.join("volumes_web-old.tf"), root.join("volumes_link.tf"))
      gone = Volume.create!(tenant: "legacy/fleet", address: "vsphere_virtual_disk.x_gone", path: "volumes/x/gone.vmdk", name: "gone", observed_at: 1.day.ago)
      Volume.create!(tenant: "legacy/homealert", address: "vsphere_virtual_disk.x_gone", path: "volumes/x/gone.vmdk", name: "gone", observed_at: 1.day.ago)
      count = sync(volume("vsphere_virtual_disk.db-1_data", "volumes/db-1/data.vmdk", declared_gb: 100, recorded_gb: 120, real_gb: 100, instance: "db-1", unit_number: 1, declared_by: "db-1"),
                   volume("vsphere_virtual_disk.web-old_data", "volumes/web-old/data.vmdk", declared_gb: 50, recorded_gb: 50),
                   volume("vsphere_virtual_disk.edited_logs", "volumes/edited/logs.vmdk", declared_gb: 1, recorded_gb: 1),
                   volume("vsphere_virtual_disk.web_new", "volumes/web/new.vmdk"), # planned only: not a volume yet
                   repo:)
      expect(count).to eq(3)
      found = Volume.where(tenant: "legacy/fleet").order(:address).to_h { [ _1.address, _1.attributes.slice("name", "declared_gb", "recorded_gb", "real_gb", "instance_name", "attached_to", "unit_number", "volumes_file") ] }
      expect(found).to eq(
        "vsphere_virtual_disk.db-1_data" => { "name" => "data", "declared_gb" => 100, "recorded_gb" => 120, "real_gb" => 100, "instance_name" => "db-1", "attached_to" => "db-1", "unit_number" => 1, "volumes_file" => nil },
        "vsphere_virtual_disk.edited_logs" => { "name" => "logs", "declared_gb" => 1, "recorded_gb" => 1, "real_gb" => nil, "instance_name" => nil, "attached_to" => nil, "unit_number" => nil, "volumes_file" => nil },
        "vsphere_virtual_disk.web-old_data" => { "name" => "data", "declared_gb" => 50, "recorded_gb" => 50, "real_gb" => nil, "instance_name" => nil, "attached_to" => nil, "unit_number" => nil, "volumes_file" => "web-old" },
        "vsphere_virtual_disk.x_gone" => { "name" => "gone", "declared_gb" => nil, "recorded_gb" => nil, "real_gb" => nil, "instance_name" => nil, "attached_to" => nil, "unit_number" => nil, "volumes_file" => nil }
      )
      expect(gone.reload.removed_at).to be_present
      expect(Volume.find_by(tenant: "legacy/homealert").removed_at).to be_nil # another root's
      expect(Volume.find_by(address: "vsphere_virtual_disk.db-1_data")).to have_attributes(last_plan_run: run, stale?: true, size_gb: 100, mount: "/srv/data")
      expect(Volume.find_by(address: "vsphere_virtual_disk.web-old_data")).to have_attributes(stale?: false, size_gb: 50, file_values: { "name" => "data", "size_gb" => 50, "path" => "volumes/web-old/data.vmdk" })

      # Its create_directories as its file on main has it, kept when no file declares it.
      made = ->(**found) { sync(volume("vsphere_virtual_disk.web_new", "volumes/web/new.vmdk", recorded_gb: 5, **found), repo:) && Volume.find_by(address: "vsphere_virtual_disk.web_new").create_directories }
      expect([ made.(declared_gb: 5, create_directories: false), made.(), made.(declared_gb: 5, create_directories: true) ]).to eq([ false, false, true ])

      sync(volume("vsphere_virtual_disk.x_gone", "volumes/x/gone.vmdk", recorded_gb: 3), repo:)
      expect(gone.reload).to have_attributes(removed_at: nil, recorded_gb: 3, size_gb: 3)
    end
  end

  it "keeps the last size read when the plan has none, until the volume is another file, on another instance or was gone" do
    Dir.mktmpdir do |repo|
      address, path = "vsphere_virtual_disk.db-1_data", "volumes/db-1/data.vmdk"
      known = Volume.create!(tenant: "legacy/fleet", address:, path:, name: "data", attached_to: "db-1", recorded_gb: 100, observed_at: 1.day.ago)
      after = lambda do |found_path = path, **found|
        known.update!(path:, recorded_gb: 100, attached_to: "db-1", removed_at: nil, real_gb: 90, **found.slice(:removed_at))
        sync(volume(address, found_path, **{ recorded_gb: 100, instance: "db-1" }, **found.except(:removed_at)), repo:)
        known.reload.real_gb
      end
      expect([ after.(), after.(instance: nil), after.(real_gb: 80) ]).to eq([ 90, 90, 80 ])
      expect([ after.(instance: "web-1"), after.("volumes/db-1/other.vmdk"), after.(removed_at: 1.hour.ago), after.(recorded_gb: 200) ]).to eq([ nil, nil, nil, nil ])
    end
  end

  # INSTANCE-RENAME: main has the new name from the merge, the instance's row once vSphere does.
  it "keeps a volume with the instance's name in the console while its rename is under way" do
    Dir.mktmpdir do |repo|
      new_tenant!("shop", root_written: true)
      vm_access!
      change = rename_change!(rename_instance!, state: "applied", merge_sha: "c" * 40, merged_at: Time.current)
      change.update_columns(state: "failed")
      seen = lambda do
        found = volume("vsphere_virtual_disk.web-1_data", Renames::VOLUME, declared_gb: 10, recorded_gb: 10, instance: "shop-1", declared_by: "shop-1")
        described_class.new(run:, tenant: "shop", plan: Struct.new(:volumes).new([ found ]), now: Time.current, repo: Pathname(repo)).call
        Volume.find_by!(tenant: "shop").attributes.values_at("instance_name", "attached_to")
      end
      expect(seen.call).to eq(%w[web-1 web-1])
      change.update_columns(rename_step: "renamed")
      expect(seen.call).to eq(%w[shop-1 shop-1])
    end
  end
end
