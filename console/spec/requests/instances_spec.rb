require "rails_helper"

# Instances (P1-IMPORT, FR-1.2; mockup instances.html).
RSpec.describe "Instances", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def rows = page.css("tbody tr").map { |tr| tr.css("td").map { _1.text.squish } }

  def instance(**attributes)
    Instance.create!(project: "fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, power_state: "on", num_cpus: 2,
                     memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.21", dns_name: "fleet-vm.example.net", os: "Debian 13",
                     observed_at: Time.utc(2026, 12, 4, 14, 2), **attributes)
  end

  it "lists each project's instances with state, size, address, OS and protection, and when they were observed" do
    instance
    instance(project: "platform", name: "lb", address: "module.lb", num_cpus: 1, memory_mb: 1024, disk_gb: 20, protected: true, dns_name: "lb.example.net")
    instance(name: "sandbox", address: "module.sandbox", power_state: "off", memory_mb: 1536)
    instance(name: "newbox", address: "module.newbox", in_state: false, power_state: nil, num_cpus: nil, ipv4: nil, dns_name: nil, os: nil)
    instance(name: "orphan", address: "module.orphan", in_git: false, power_state: "suspended")
    instance(name: "unknown", address: "module.unknown", power_state: nil)
    instance(name: "paused", address: "module.paused", power_state: "suspended")
    instance(name: "gone", address: "module.gone", removed_at: Time.current)
    get instances_path
    expect(response).to have_http_status(:ok)
    expect(rows.map(&:first)).to eq([ "fleet Debian 13 · fleet", "newbox fleet", "orphan Debian 13 · fleet", "paused Debian 13 · fleet",
                                      "sandbox Debian 13 · fleet", "unknown Debian 13 · fleet", "lb protected Debian 13 · platform" ])
    expect(rows.first).to eq([ "fleet Debian 13 · fleet", "Running", "2 vCPU, 4 GB, 40 GB", "fleet-vm.example.net 192.0.2.21", "—", "—", "—", "—" ])
    expect(rows.map(&:second)).to eq([ "Running", "Not created yet", "Not in git", "Suspended", "Stopped", "Unknown", "Running" ])
    expect(rows[4][2]).to eq("2 vCPU, 1.5 GB, 40 GB")
    expect(rows[1][2..3]).to eq([ "—", "—" ])
    expect(page.text).to include("7 instances", "Observed from vSphere by each project's last plan, 4 Dec 14:02 UTC")
  end

  it "filters by the chosen project, and says when a project is planning" do
    instance
    instance(project: "platform", name: "lb", address: "module.lb")
    Run.create!(job_type: "plan", parameters: { "project" => "platform" }, project: "platform", **Run.starter_columns(operator))
    get instances_path(project: "platform")
    expect(rows.map(&:first)).to eq([ "lb Debian 13" ])
    expect(page.text).to include("Project: platform", "planning platform")
  end

  it "refuses a project that doesn't exist instead of meaning every project, and follows plan ends live (R76-10)" do
    expect { post refresh_instances_path(project: "nope") }.not_to change(Run, :count)
    expect(response).to redirect_to(instances_path)
    expect(flash[:alert]).to eq("There is no project nope.")
    get instances_path
    expect(page.at_css("turbo-cable-stream-source")["signed-stream-name"]).to eq(Turbo::StreamsChannel.signed_stream_name(:instances))
  end

  it "says how to fill the list when there are no instances yet" do
    get instances_path
    expect(page.text).to include("Refresh starts a plan for each project")
    expect(page.css("form[action='#{refresh_instances_path}']")).to be_present
  end

  it "refreshes with a plan for each project not already planning, or for the chosen one" do
    Run.create!(job_type: "plan", parameters: { "project" => "fleet" }, project: "fleet", state: "running", **Run.starter_columns(operator))
    expect { post refresh_instances_path }.to change(Run, :count).by(3)
    expect(Run.where(state: "queued").pluck(:project)).to contain_exactly("homealert", "shadetree", "platform")
    expect(flash[:notice]).to eq("Planning homealert, shadetree, and platform. This page reloads when each plan ends.")
    expect { post refresh_instances_path(project: "shadetree") }.not_to change(Run, :count)
    expect(flash[:notice]).to eq("Each project is already planning.")
    expect(response).to redirect_to(instances_path(project: "shadetree"))
  end
end
