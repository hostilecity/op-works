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
      [ [ "request", [ delete ] ], [ "request", [ { "write" => write["write"].except("image_ovf") } ] ], [ "resize", [ delete ] ], [ "retire", [ write ] ],
        [ "agent_version", [ write ] ], [ "request", [ { "agent_version" => "0.2.0" } ] ] ].each do |kind, files|
        expect { described_class.propose!(root: "legacy/fleet", title: "x", files:, actor: operator, kind:) }.to raise_error(ActiveRecord::RecordInvalid, /Files must/), [ kind, files ].inspect
      end
      expect(described_class.propose!(root: "legacy/fleet", title: "x", files: [ delete ], actor: operator, kind: "retire").target_path).to eq(delete["delete"])
      expect { described_class.propose!(root: "legacy/fleet", title: "x", files: [ { "agent_version" => "v1" } ], actor: operator, kind: "agent_version") }
        .to raise_error(ActiveRecord::RecordInvalid, /Files aren't generated files/) # FR-1.5: a bare release only
    end

    it "approves a plan that needs the VM off only with the confirmation" do
      change = described_class.create!(root: "legacy/fleet", title: "x", kind: "resize", files: [ write ], state: "waiting_for_approval", plan_hash: "f" * 64, head_sha: "b" * 40,
                                       base_sha: "a" * 40, pr_number: 7, needs_power_off: true, **described_class.requested_by(operator))
      expect(change.approve!(actor: operator, plan_hash: "f" * 64)).to be(false)
      expect(change.approve!(actor: operator, plan_hash: "f" * 64, power_off: true)).to be(true)
    end

    it "knows only its kinds" do
      expect { described_class.propose!(root: "legacy/fleet", title: "x", files: [ write ], actor: operator, kind: "rename") }.to raise_error(ActiveRecord::RecordInvalid, /Kind/)
    end
  end

  it "lets only one fleet agent change be pending, as the database enforces (FR-1.5, review R106-5)" do
    files = [ { "agent_version" => "0.2.0" } ]
    first = described_class.propose!(root: described_class.agent_version_root, title: "a", files:, kind: "agent_version", actor: operator)
    expect { described_class.create!(root: described_class.agent_version_root, title: "b", files: [ { "agent_version" => "0.3.0" } ], kind: "agent_version", **described_class.requested_by(operator)) }
      .to raise_error(ActiveRecord::RecordNotUnique)
    first.update!(state: "rejected")
    expect(described_class.propose!(root: described_class.agent_version_root, title: "c", files:, kind: "agent_version", actor: operator).agent_version).to eq("0.2.0")
    expect(first.agent_version).to eq("0.2.0")
    expect(described_class.new(kind: "retire").agent_version).to be_nil
  end
end
