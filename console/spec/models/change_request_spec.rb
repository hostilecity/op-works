require "rails_helper"

# A change made through a pull request (P2-APPROVE-APPLY, FR-S.2).
RSpec.describe ChangeRequest do
  include ActiveJob::TestHelper

  let(:operator) { create(:operator) }
  let(:write) { { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest" } } }

  it "proposes: records the change, names its branch, audits it and starts a propose run, all together" do
    change = described_class.propose!(project: "fleet", title: "Add stg-fleet", files: [ write ], actor: operator)
    expect(change).to have_attributes(state: "proposing", branch: "console/change-#{change.id}", requested_by_label: operator.email)
    expect(change.paths).to eq([ "tf-config/projects/fleet/instance_stg-fleet.tf" ])
    expect(Run.sole).to have_attributes(job_type: "propose", parameters: { "project" => "fleet", "change_request" => change.id })
    expect(AuditEvent.find_by!(action: "change_request.proposed").changeset).to eq("files" => change.paths)
  end

  it "takes only generated files of its own project" do
    bad = [
      [], "x", [ { "write" => { "name" => "Bad" } } ], [ { "write" => write["write"].merge("rm" => 1) } ], [ { "delete" => "tf-config/projects/shadetree/instance_x.tf" } ],
      [ { "delete" => "tf-config/projects/fleet/providers.tf" } ], [ write, write ], [ { "other" => 1 } ]
    ]
    bad.each do |files|
      expect { described_class.propose!(project: "fleet", title: "x", files:, actor: operator) }.to raise_error(ActiveRecord::RecordInvalid, /Files/), files.inspect
    end
    expect([ described_class.count, Run.count ]).to eq([ 0, 0 ])
  end

  describe "resize and retire (P2-RESIZE-RETIRE)" do
    let(:instance) { Instance.create!(project: "fleet", name: "stg-fleet", address: "module.stg-fleet", in_git: true, in_state: true) }

    it "finds the values the console last generated an instance's file with, skipping retires and other projects" do
      expect(described_class.generated_values(instance)).to be_nil
      first = described_class.propose!(project: "fleet", title: "a", files: [ write ], actor: operator)
      expect(described_class.generated_values(instance)).to be_nil # not applied yet
      first.update!(state: "applied")
      described_class.propose!(project: "shadetree", title: "b", files: [ { "write" => write["write"].merge("num_cpus" => 8) } ], actor: operator).update!(state: "applied")
      described_class.propose!(project: "fleet", title: "c", files: [ { "write" => write["write"].merge("name" => "other") } ], actor: operator).update!(state: "applied")
      described_class.propose!(project: "fleet", title: "d", files: [ { "delete" => "tf-config/projects/fleet/instance_stg-fleet.tf" } ], actor: operator, kind: "retire").update!(state: "applied")
      expect(described_class.generated_values(instance)).to eq(write["write"])
      described_class.propose!(project: "fleet", title: "e", files: [ { "write" => write["write"].merge("disk_gb" => 60) } ], actor: operator, kind: "resize").update!(state: "applied")
      expect(described_class.generated_values(instance)).to include("disk_gb" => 60)
    end

    it "knows only its kinds" do
      expect { described_class.propose!(project: "fleet", title: "x", files: [ write ], actor: operator, kind: "move") }.to raise_error(ActiveRecord::RecordInvalid, /Kind/)
    end
  end
end
