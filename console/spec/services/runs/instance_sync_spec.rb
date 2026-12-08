require "rails_helper"

# Recording a plan's instances (P1-IMPORT).
RSpec.describe Runs::InstanceSync do
  let(:operator) { create(:operator) }
  let(:run) { Run.create!(job_type: "plan", parameters: { "project" => "fleet" }, project: "fleet", **Run.starter_columns(operator)) }
  let(:plan) { Runs::TerraformPlan.parse(file_fixture("plan_fleet.json").read) }

  def sync(project: "fleet", with: plan) = described_class.new(run:, project:, plan: with, now: Time.current).call

  it "gives the OS only to the six imported VMs, by project, and reloads open Instances pages (R76-10, R76-11)" do
    expect { sync }.to have_enqueued_job(Turbo::Streams::BroadcastStreamJob).with(Turbo::StreamsChannel.send(:stream_name_from, :instances), content: a_string_including("refresh"))
    expect(Instance.order(:name).pluck(:name, :os)).to eq([ [ "fleet", "Debian 13" ], [ "newbox", nil ], [ "sandbox", "Debian 13" ] ])
    sync(project: "homealert")
    expect(Instance.where(project: "homealert").pluck(:os)).to all(be_nil) # fleet and sandbox aren't homealert's
  end

  it "records each instance, giving those already in state the imported OS" do
    freeze_time do
      expect(sync).to eq(3)
      fleet = Instance.find_by!(project: "fleet", name: "fleet")
      expect(fleet).to have_attributes(in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.21",
                                       dns_name: "fleet-vm.example.net", os: "Debian 13", observed_at: Time.current, last_plan_run: run, protected: false)
      expect(Instance.find_by!(name: "newbox")).to have_attributes(in_state: false, planned_action: "create", os: nil)
    end
  end

  it "keeps protection and the OS, marks instances gone from git and state as removed, and brings one back" do
    sync
    fleet = Instance.find_by!(name: "fleet")
    fleet.update!(protected: true, os: "Debian 13.2")
    json = JSON.parse(file_fixture("plan_fleet.json").read)
    json["configuration"]["root_module"]["module_calls"].delete("newbox")
    json["resource_changes"].reject! { _1["module_address"] == "module.newbox" }
    sync(with: Runs::TerraformPlan.new(json))
    expect(fleet.reload).to have_attributes(protected: true, os: "Debian 13.2")
    expect(Instance.find_by!(name: "newbox").removed_at).to be_present
    expect(Instance.current.pluck(:name)).to contain_exactly("fleet", "sandbox")
    sync
    expect(Instance.find_by!(name: "newbox").removed_at).to be_nil
  end

  it "records each instance's image family: the imported six as Debian 13, a console build's from its image, others unknown (ADR 0020)" do
    sync
    expect(Instance.order(:name).pluck(:name, :family)).to eq([ [ "fleet", "debian13" ], [ "newbox", nil ], [ "sandbox", "debian13" ] ])
    build = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, **Run.starter_columns(operator))
    Image.create!(family: "debian13", version: "debian13-2026-w50", build_run: build, ova_path: "/rails/storage/images/x.ova")
    newbox = Instance.find_by!(name: "newbox")
    newbox.update_columns(ovf_path: "/rails/storage/images/x.ova")
    described_class.new(run:, project: "fleet", plan:, now: Time.current).send(:family_of, newbox).then { expect(_1).to eq("debian13") }
  end

  it "protects the console's own VM when it first sees it" do
    json = { "configuration" => { "root_module" => { "module_calls" => { "console" => { "source" => "../../modules/vm" }, "lb" => { "source" => "../../modules/vm" } } } } }
    sync(project: "platform", with: Runs::TerraformPlan.new(json))
    expect(Instance.where(project: "platform").pluck(:name, :protected).to_h).to eq("console" => true, "lb" => false)
  end
end
