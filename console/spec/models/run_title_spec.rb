require "rails_helper"

# What runs are called (ACTIVITY-CHANGES): every job type has a name and words, in each state's form.
RSpec.describe RunTitle do
  def title(type, state = "succeeded", **parameters)
    described_class.new(Run.new(id: 1, job_type: type, state:, root: parameters.delete(:root) || "app", parameters: parameters.stringify_keys, created_at: Time.current), change: nil, failure: nil).to_s
  end

  it "has words for every job type the console runs" do
    expect(described_class::TYPES.keys).to match_array(Runs.job_classes.keys)
    expect(described_class.types.map(&:first).uniq.size).to eq(described_class::TYPES.size)
  end

  it "says what a run did, is doing, will do or couldn't do" do
    on = { instance: "db-1" }
    expect(%w[queued running succeeded failed cancelled].map { title("restore_test", _1, **on) })
      .to eq([ "Restore a test copy of db-1's backup", "Restoring a test copy of db-1's backup", "Restored a test copy of db-1's backup", "Couldn't restore a test copy of db-1's backup", "Restore a test copy of db-1's backup" ])
    expect([ title("plan"), title("plan", root: "network"), title("plan", root: "host") ]).to eq([ "Checked for drift in app", "Checked for drift in the network", "Checked for drift in the host" ])
    expect(title("image_build", image: "debian13")).to eq("Built an image, #{ImageFamilies['debian13'].label}")
    expect(title("image_build", image: "old9")).to eq("Built an image, old9")
    expect([ title("integration_check", integration: "github_app"), title("integration_check") ]).to eq([ "Tested the GitHub connection", "Tested the connection" ])
    expect([ title("backup_now", **on), title("volumes", "running", **on), title("tunnel_read", **on), title("size_check", **on) ]).to eq([ "Backed up db-1", "Setting up volumes on db-1", "Read the tunnel on db-1", "Measured disks on db-1" ])
    expect([ title("system_disk", "running", **on), title("system_disk", "failed", **on) ]).to eq([ "Growing db-1's filesystem", "Couldn't grow db-1's filesystem" ])
    expect(title("apply", change_request: 12)).to eq("Carried out change #12")
    expect([ title("fleet_preregister"), title("backup_apply", **on) ]).to eq([ "Fleet preregister", "Backup apply on db-1" ]) # from before, kept for their rows
  end
end
