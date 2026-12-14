require "rails_helper"

# Sizes are read daily (P5-SIZES, FR-5.5): every current instance gets a size check, once VM access is set up.
RSpec.describe SizeChecksJob do
  let(:operator) { create(:operator) }

  def instance(name, in_state: true) = Instance.create!(tenant: "legacy/fleet", name:, address: "module.#{name}", in_git: true, in_state:)

  it "checks each created instance, as the system, once VM access is set up, and not twice; daily in production" do
    instance("fleet")
    instance("sandbox")
    instance("planned", in_state: false)
    expect { described_class.perform_now }.not_to change(Run, :count)

    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }
    Runs.check_sizes!(tenant: "legacy/fleet", name: "sandbox", actor: operator)
    expect { described_class.perform_now }.to change(Run, :count).by(1)
    run = Run.order(:id).last
    expect([ run.job_type, run.parameters, run.started_by_type ]).to eq([ "size_check", { "tenant" => "legacy/fleet", "instance" => "fleet" }, "system" ])
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production").fetch("check_sizes")
    expect(schedule).to eq("class" => "SizeChecksJob", "schedule" => "55 5 * * * Etc/UTC")
  end
end
