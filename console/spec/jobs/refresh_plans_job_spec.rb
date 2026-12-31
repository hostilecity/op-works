require "rails_helper"

# Drift is found within the hour (P1-DRIFT, AC-1.2): every tenant's root that's written gets a read-only plan, started by
# the system; a new tenant's root not written yet has no folder to plan.
RSpec.describe RefreshPlansJob do
  it "starts a plan of each written tenant root not already planning, as the system, and is scheduled hourly in production" do
    new_tenant!("web") # its root isn't written: nothing to plan
    Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "queued", **Run.starter_columns(Audit::SYSTEM))
    expect { described_class.perform_now }.to change(Run, :count).by(3)
    started = Run.where.not(root: "legacy/fleet")
    expect(started.pluck(:job_type, :started_by_type).uniq).to eq([ [ "plan", "system" ] ])
    expect(started.map { _1.parameters["root"] }).to match_array(%w[legacy/homealert legacy/platform legacy/shadetree])
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production").fetch("refresh_plans")
    expect(schedule).to eq("class" => "RefreshPlansJob", "schedule" => "every hour at minute 7")
  end

  it "plans the root of a tenant being deleted only while a volume is left in it" do
    new_tenant!("shop", state: "deleting", root_written: true)
    roots = -> { Run.delete_all && described_class.perform_now && Run.pluck(:root) }
    expect(roots.call).not_to include("shop")
    volume = Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.web-old_stats", path: "volumes/web-old/stats.vmdk", name: "stats", volumes_file: "web-old", observed_at: Time.current)
    expect(roots.call).to include("shop")
    volume.update!(removed_at: Time.current)
    expect(roots.call).not_to include("shop")
  end
end
