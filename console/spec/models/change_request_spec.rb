require "rails_helper"

# A change made through a pull request (P2-APPROVE-APPLY, FR-S.2).
RSpec.describe ChangeRequest do
  include ActiveJob::TestHelper

  let(:operator) { create(:operator) }
  let(:write) { { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" } } }

  it "proposes: records the change, names its branch, audits it and starts a propose run, all together" do
    change = described_class.propose!(root: "legacy/fleet", title: "Add stg-fleet", files: [ write ], actor: operator)
    expect(change).to have_attributes(state: "proposing", branch: "console/change-#{change.id}", requested_by_label: operator.email)
    expect(change.paths).to eq([ "tf-config/projects/fleet/instance_stg-fleet.tf" ])
    expect(Run.sole).to have_attributes(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => change.id })
    expect(AuditEvent.find_by!(action: "change_request.proposed").changeset).to eq("files" => change.paths)
  end

  it "takes only generated files of its own project" do
    bad = [
      [], "x", [ { "write" => { "name" => "Bad" } } ], [ { "write" => write["write"].merge("rm" => 1) } ], [ { "delete" => "tf-config/projects/shadetree/instance_x.tf" } ],
      [ { "delete" => "tf-config/projects/fleet/providers.tf" } ], [ write, write ], [ { "other" => 1 } ]
    ]
    bad.each do |files|
      expect { described_class.propose!(root: "legacy/fleet", title: "x", files:, actor: operator) }.to raise_error(ActiveRecord::RecordInvalid, /Files/), files.inspect
    end
    expect([ described_class.count, Run.count ]).to eq([ 0, 0 ])
  end

  # LEGACY-TENANT-DELETE: one entry naming a legacy tenant's own root and the step delete; the folder is the root's, whole.
  it "takes a tenant_root change only for a legacy tenant's own root, whole" do
    good = [ { "tenant_root" => { "tenant" => "legacy/fleet", "step" => "delete" } } ]
    change = described_class.new(root: "legacy/fleet", kind: "tenant_root", title: "x", files: good, **described_class.requested_by(operator))
    expect(change).to be_valid
    expect([ change.paths, change.target_path, change.roots ]).to eq([ [ "tf-config/projects/fleet" ], "tf-config/projects/fleet", [ "legacy/fleet" ] ])
    [
      [ { "tenant_root" => { "tenant" => "legacy/shadetree", "step" => "delete" } } ], [ { "tenant_root" => { "tenant" => "legacy/fleet", "step" => "write" } } ],
      [ { "tenant_root" => "legacy/fleet" } ], [ { "delete" => "tf-config/projects/fleet/providers.tf" } ], good + good
    ].each do |files|
      expect(described_class.new(root: "legacy/fleet", kind: "tenant_root", title: "x", files:, **described_class.requested_by(operator))).not_to be_valid, files.inspect
    end
    web = new_tenant!("web", root_written: true)
    expect(described_class.new(root: web.key, kind: "tenant_root", title: "x", files: [ { "tenant_root" => { "tenant" => "web", "step" => "delete" } } ])).not_to be_valid
  end

  # VOLUME-DISKS: an Add writes the instance's file with volumes; an Attach that, then the volumes file its volume
  # leaves; a retire may write its own volumes file last.
  it "takes a volume change's and a retire's volumes files only in their shapes" do
    volumes = [ { "name" => "data", "size_gb" => 5, "unit" => 1, "path" => "volumes/old/data.vmdk" } ]
    with = { "write" => write["write"].merge("disk_uuid" => true, "volumes" => volumes) }
    left = ->(name, kept = []) { { "volumes" => { "name" => name, "volumes" => kept } } }
    change = ->(kind, files) { described_class.new(root: "legacy/fleet", kind:, title: "x", files:, **described_class.requested_by(operator)) }
    expect(change.("volume_add", [ with ])).to be_valid
    expect(change.("volume_attach", [ with, left.("old") ])).to be_valid
    expect(change.("volume_attach", [ with, left.("stg-fleet") ])).to be_valid # one detached from this very instance
    expect(change.("volume_attach", [ with, left.("old") ]).file_operations.last).to eq([ :delete, "tf-config/projects/fleet/volumes_old.tf" ])
    kept = [ { "name" => "logs", "size_gb" => 1, "path" => "volumes/old/logs.vmdk" } ]
    expect(change.("volume_attach", [ with, left.("old", kept) ]).file_operations.last.last).to be_a(Generated::VolumesFile)
    expect(change.("retire", [ { "delete" => "tf-config/projects/fleet/instance_stg-fleet.tf" }, left.("stg-fleet", kept) ])).to be_valid
    services = { "delete" => "tf-config/projects/fleet/instance_stg-fleet.services.yml" }
    expect(change.("retire", [ { "delete" => "tf-config/projects/fleet/instance_stg-fleet.tf" }, services, left.("stg-fleet", kept) ])).to be_valid
    # Another instance's services file is never a retire's to delete, nor any other kind's.
    other = change.("retire", [ { "delete" => "tf-config/projects/fleet/instance_stg-fleet.tf" }, { "delete" => "tf-config/projects/fleet/instance_web-1.services.yml" } ])
    expect(other.tap(&:validate).errors[:files]).to include("must be the instance's file, then its tunnel file, for a retire")
    expect(change.("services", [ services ])).not_to be_valid
    {
      [ "volume_add", [ write ] ] => "must write the instance's file with its volumes for a volume_add",
      [ "volume_add", [ with, left.("old", kept) ] ] => "must be the instance's file alone for a volume_add",
      [ "volume_add", [ with, left.("old") ] ] => "can delete only fleet (Legacy)'s instance files",
      [ "volume_attach", [ with ] ] => "must be the instance's file, then the volumes file its volume leaves, for a volume_attach",
      [ "volume_attach", [ with, { "volumes" => "old" } ] ] => "aren't generated files (NoMethodError)",
      [ "volume_attach", [ { "delete" => "tf-config/projects/fleet/instance_stg-fleet.tf" }, left.("old") ] ] => "must write the instance's file with its volumes for a volume_attach",
      [ "retire", [ { "delete" => "tf-config/projects/fleet/instance_stg-fleet.tf" }, left.("other", kept) ] ] => "must write the retired instance's own volumes file, with its volumes, for a retire",
      [ "retire", [ { "delete" => "tf-config/projects/fleet/instance_stg-fleet.tf" }, left.("stg-fleet") ] ] => "can delete only fleet (Legacy)'s instance files"
    }.each do |(kind, files), words|
      found = change.(kind, files)
      expect(found).not_to be_valid, files.inspect
      expect(found.errors[:files]).to include(words), files.inspect
    end
    expect(described_class.pending_volumes_file("legacy/fleet", "old")).to be_nil
    open = described_class.propose!(root: "legacy/fleet", kind: "volume_attach", title: "x", files: [ with, left.("old") ], actor: operator)
    expect(described_class.pending_volumes_file("legacy/fleet", "old")).to eq(open)
    expect(described_class.pending_volumes_file("legacy/shadetree", "old")).to be_nil
  end

  # VOLUME-DELETE-ATTACHED: out of the instance's file, and kept in its own volumes file.
  it "takes a Detach's two files only when they move that one volume" do
    path = "volumes/stg-fleet/logs.vmdk"
    volume = { "name" => "logs", "size_gb" => 5, "path" => path }
    base = { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "disk_uuid" => true }
    without, with = [ [], [ volume.merge("unit" => 1) ] ].map { |volumes| { "write" => base.merge("volumes" => volumes) } }
    kept = ->(name, volumes) { { "volumes" => { "name" => name, "volumes" => volumes } } }
    detach = ->(files, volume_path = path) { described_class.new(root: "legacy/fleet", title: "Detach", kind: "volume_detach", volume_path:, files:, **described_class.requested_by(operator)).tap(&:validate) }
    expect(detach.([ without, kept.("stg-fleet", [ volume ]) ]).errors).to be_empty
    expect(detach.([ without, kept.("stg-fleet", [ volume ]) ], nil).errors[:volume_path]).to be_present
    { [ without ] => "must be the instance's file, then its volumes file, for a volume_detach", [ without, kept.("web-1", [ volume ]) ] => "must be the instance's file, then its volumes file, for a volume_detach",
      [ with, kept.("stg-fleet", [ volume ]) ] => "must take the volume out of the instance's file and keep it in its volumes file",
      [ without, kept.("stg-fleet", [ volume.merge("name" => "old", "path" => "volumes/stg-fleet/old.vmdk") ]) ] => "must take the volume out of the instance's file and keep it in its volumes file" }
      .each { |files, words| expect(detach.(files).errors[:files]).to include(words), files.inspect }
  end

  # VOLUME-DISKS part 3: a Grow or a Delete writes the one file that declares the volume, with it grown or without it.
  it "takes a volume's Grow and Delete only as the one file declaring it, and only with its file" do
    path = "volumes/stg-fleet/data.vmdk"
    grown = { "write" => write["write"].merge("disk_uuid" => true, "volumes" => [ { "name" => "data", "size_gb" => 9, "unit" => 1, "path" => path } ]) }
    gone = { "write" => write["write"].merge("disk_uuid" => true, "volumes" => []) }
    unattached = ->(kept) { { "volumes" => { "name" => "old", "volumes" => kept } } }
    change = ->(kind, files, volume_path = path) { described_class.new(root: "legacy/fleet", kind:, title: "x", files:, volume_path:, **described_class.requested_by(operator)) }
    expect(change.("volume_grow", [ grown ])).to be_valid
    expect(change.("volume_delete", [ gone ])).to be_valid
    expect(change.("volume_grow", [ unattached.([ { "name" => "data", "size_gb" => 9, "path" => "volumes/old/data.vmdk" } ]) ], "volumes/old/data.vmdk")).to be_valid
    expect(change.("volume_delete", [ unattached.([]) ], "volumes/old/data.vmdk").file_operations.sole).to eq([ :delete, "tf-config/projects/fleet/volumes_old.tf" ])
    {
      [ "volume_grow", [ gone ] ] => "must still declare the volume it grows",
      [ "volume_delete", [ grown ] ] => "must no longer declare the volume it deletes",
      [ "volume_grow", [ grown, unattached.([ { "name" => "logs", "size_gb" => 1, "path" => "volumes/old/logs.vmdk" } ]) ] ] => "must be the file that declares the volume, alone, for a volume_grow"
    }.each do |(kind, files), words|
      found = change.(kind, files).tap(&:validate).errors[:files]
      expect(found).to include(words), [ kind, files, found ].inspect
    end
    expect(change.("volume_grow", [ grown ], nil).tap(&:validate).errors[:volume_path]).to be_present
    expect(change.("volume_add", [ grown ]).tap(&:validate).errors[:volume_path]).to be_present
  end

  # VOLUME-DISKS part 4: a request's files, its attached volumes' volumes files last.
  it "takes a request's volumes files only after its instance's file and services file, each once, with volumes to attach" do
    created = write["write"].merge("image_ovf" => "/rails/storage/images/d.ova", "disk_uuid" => true)
    with = { "write" => created.merge("volumes" => [ { "name" => "uploads", "size_gb" => 2, "unit" => 1, "path" => "volumes/lab-3/uploads.vmdk" } ]) }
    left = ->(name, attaches = [ "volumes/lab-3/uploads.vmdk" ]) { { "volumes" => { "name" => name, "volumes" => [], "attaches" => attaches } } }
    request = ->(files) { described_class.new(root: "legacy/fleet", kind: "request", title: "x", files:, **described_class.requested_by(operator)).tap(&:validate) }
    expect(request.([ with, left.("lab-3") ]).errors[:files]).to be_empty
    order = "must be the instance's file, then its services file, then the volumes files its volumes leave, for a request"
    {
      [ with, left.("lab-3"), left.("lab-3") ] => "can't name one file twice",
      [ { "write" => created }, left.("lab-3") ] => order,
      [ with, left.("lab-3", nil) ] => order, # it names what it takes
      [ with, left.("lab-3", []) ] => order,
      [ with, left.("lab-3", [ "volumes/lab-3/other.vmdk" ]) ] => order, # only volumes the instance gets
      [ with, left.("lab-3"), left.("lab-4") ] => order # each taken once
    }.each do |files, words|
      expect(request.(files).errors[:files]).to include(words), files.inspect
    end
  end

  describe "resize and retire (P2-RESIZE-RETIRE)" do
    let(:instance) { Instance.create!(tenant: "legacy/fleet", name: "stg-fleet", address: "module.stg-fleet", in_git: true, in_state: true) }

    def merged(title, files, at:, kind: "resize", state: "applied", root: "legacy/fleet")
      described_class.create!(root:, title:, files:, kind:, state:, merge_sha: "c" * 40, merged_at: at, **described_class.requested_by(operator))
    end

    it "finds the values main's file has: the last change merged for it, by when it merged (review R91-3)" do
      expect(described_class.generated_values(instance)).to be_nil
      first = described_class.propose!(root: "legacy/fleet", title: "a", files: [ write ], actor: operator)
      expect(described_class.generated_values(instance)).to be_nil # not merged yet
      first.merged!("c" * 40)
      expect(first.reload.merged_at).to be_present
      first.update!(state: "applied", guest_grows_disk: true)
      expect(described_class.generated_values(instance)).to eq(write["write"])
      expect(described_class.creating_request(instance)).to eq(first)

      merged("other tenant", [ { "write" => write["write"].merge("num_cpus" => 8) } ], at: 1.minute.from_now, root: "legacy/shadetree")
      merged("other name", [ { "write" => write["write"].merge("name" => "other") } ], at: 1.minute.from_now)
      expect(described_class.generated_values(instance)).to eq(write["write"])

      late = merged("merged later, created earlier", [ { "write" => write["write"].merge("disk_gb" => 70) } ], at: 2.minutes.from_now)
      merged("created later, merged earlier", [ { "write" => write["write"].merge("disk_gb" => 60) } ], at: 1.minute.from_now)
      late.update_columns(id: 1) # id order isn't merge order
      expect(described_class.generated_values(instance)).to include("disk_gb" => 70)

      failed = merged("merged, apply failed", [ { "write" => write["write"].merge("disk_gb" => 80) } ], at: 3.minutes.from_now, state: "failed")
      expect(described_class.generated_values(instance)).to include("disk_gb" => 80) # it is what main has
      expect(described_class.pending_for(instance)).to eq(failed)
      failed.update!(state: "applied")

      merged("retire", [ { "delete" => instance.instance_file } ], at: 4.minutes.from_now, kind: "retire")
      expect([ described_class.generated_values(instance), described_class.creating_request(instance) ]).to eq([ nil, nil ])
      expect(described_class.generated_values(Instance.new(tenant: "legacy/fleet", name: "x", address: "module.x[0]", in_git: true))).to be_nil # no file of its own
    end

    it "matches the files to the kind (review R91-7)" do
      delete = { "delete" => "tf-config/projects/fleet/instance_stg-fleet.tf" }
      [ [ "request", [ delete ] ], [ "request", [ { "write" => write["write"].except("image_ovf") } ] ], [ "resize", [ delete ] ], [ "retire", [ write ] ] ].each do |kind, files|
        expect { described_class.propose!(root: "legacy/fleet", title: "x", files:, actor: operator, kind:) }.to raise_error(ActiveRecord::RecordInvalid, /Files must/), [ kind, files ].inspect
      end
      expect(described_class.propose!(root: "legacy/fleet", title: "x", files: [ delete ], actor: operator, kind: "retire").target_path).to eq(delete["delete"])
    end

    it "approves a plan that needs the VM off only with the confirmation" do
      change = described_class.create!(root: "legacy/fleet", title: "x", kind: "resize", files: [ write ], state: "waiting_for_approval", plan_hash: "f" * 64, head_sha: "b" * 40,
                                       base_sha: "a" * 40, pr_number: 7, needs_power_off: true, **described_class.requested_by(operator))
      expect(change.approve!(actor: operator, plan_hash: "f" * 64)).to be(false)
      expect(change.approve!(actor: operator, plan_hash: "f" * 64, power_off: true)).to be(true)
    end

    it "knows only its kinds, and no longer agent_version, which went with the version file (owner, 2026-12-17)" do
      expect { described_class.propose!(root: "legacy/fleet", title: "x", files: [ write ], actor: operator, kind: "repaint") }.to raise_error(ActiveRecord::RecordInvalid, /Kind/)
      expect { described_class.propose!(root: "legacy/fleet", title: "x", files: [ write ], actor: operator, kind: "agent_version") }.to raise_error(ActiveRecord::RecordInvalid, /Kind/)
    end
  end
end
