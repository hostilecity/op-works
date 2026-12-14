require "rails_helper"

# Drift in services shows within a day (P4-INSTALL, AC-4.2): every instance with services on main gets a check.
RSpec.describe ServiceChecksJob do
  let(:operator) { create(:operator) }

  def services(tenant, name, state: "generated", services: { "docker" => {} })
    InstanceService.create!(tenant:, name:, state:, services:, commit_sha: "a" * 40, synced_at: Time.current)
  end

  def instance(tenant, name) = Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true)

  it "checks each current instance with services, as the system, once VM access is set up; daily in production" do
    expect { described_class.perform_now }.not_to change(Run, :count) # VM access isn't set up

    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }
    %w[fleet sandbox].each { instance("legacy/fleet", _1) }
    instance("legacy/fleet", "bare")
    services("legacy/fleet", "fleet")
    services("legacy/fleet", "sandbox")
    services("legacy/fleet", "bare", services: {})
    services("legacy/fleet", "edited", state: "edited", services: {})
    services("legacy/fleet", "gone") # no current instance
    Runs.check_services!(tenant: "legacy/fleet", name: "sandbox", actor: operator) # already on its way

    expect { described_class.perform_now }.to change(Run, :count).by(1)
    run = Run.order(:id).last
    expect([ run.job_type, run.parameters, run.started_by_type ]).to eq([ "service_check", { "tenant" => "legacy/fleet", "instance" => "fleet" }, "system" ])
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production").fetch("check_services")
    expect(schedule).to eq("class" => "ServiceChecksJob", "schedule" => "40 4 * * * Etc/UTC")
  end
end
