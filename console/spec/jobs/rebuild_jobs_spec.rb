require "rails_helper"

# A rebuild's apply (VOLUME-REBUILD, ADR 0017), against stand-ins for git and terraform. Its plan replaces the VM alone,
# its volumes attached again at their units; anything else is refused. Once applied, the volumes step runs first, and
# the services are installed again only once it has succeeded. No host is reached.
RSpec.describe "Rebuild runs" do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let(:path) { "volumes/db-1/data.vmdk" }
  let(:data) { { "name" => "data", "size_gb" => 100, "unit" => 1, "path" => path } }
  let(:values) do
    { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 60, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
      "image_ovf" => "/rails/storage/images/debian13-2026-w51/debian13-2026-w51.ova", "disk_uuid" => true, "volumes" => [ data ] }
  end
  let(:disks) { [ { "label" => "disk0", "size" => 60, "unit_number" => 0, "attach" => false }, { "label" => "volume-data", "size" => 100, "unit_number" => 1, "attach" => true, "path" => path } ] }
  let!(:checks) { stub_ci(ci_passed) }
  let!(:merge) do
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
  end

  before do
    answer("head", merge_sha)
    allow_any_instance_of(Runs::ApplyJob).to receive(:sleep) # rubocop:disable RSpec/AnyInstance
  end

  def resource(address, type, actions, before, after, module_address: "module.db-1", name: nil)
    { "address" => address, "module_address" => module_address, "mode" => "managed", "type" => type, "name" => name,
      "change" => { "actions" => actions, "before" => before, "after" => after, "after_unknown" => {} } }.compact
  end

  # db-1's root replacing its VM through the marker: the new VM's disks (after), its record updated, and extra changes.
  def plan(after: disks, extra: [])
    file_values = { "vmdk_path" => path, "size" => 100, "type" => "thin" }
    vm = { "address" => "module.db-1.vsphere_virtual_machine.this", "mode" => "managed", "type" => "vsphere_virtual_machine",
           "values" => { "name" => "db-1", "power_state" => "on", "num_cpus" => 2, "memory" => 4096, "disk" => disks } }
    file = { "address" => "vsphere_virtual_disk.db-1_data", "mode" => "managed", "type" => "vsphere_virtual_disk", "values" => file_values }
    changes = [
      resource("module.db-1.terraform_data.rebuild", "terraform_data", %w[update], { "input" => nil }, { "input" => "1" }, name: "rebuild"),
      resource("module.db-1.vsphere_virtual_machine.this", "vsphere_virtual_machine", %w[delete create], { "disk" => disks }, { "disk" => after }),
      resource("module.db-1.cloudflare_record.this[0]", "cloudflare_record", %w[update], { "content" => "192.0.2.5" }, { "content" => nil })
    ]
    { "format_version" => "1.2", "configuration" => { "root_module" => { "module_calls" => { "db-1" => { "source" => "../../modules/vm" } } } },
      "prior_state" => { "values" => { "root_module" => { "resources" => [ file ], "child_modules" => [ { "address" => "module.db-1", "resources" => [ vm ] } ] } } },
      "planned_values" => { "root_module" => { "resources" => [ file ] } }, "resource_changes" => changes + extra }
  end

  def approved(json)
    plan_json(json)
    fingerprint = Runs::TerraformPlan.new(json).fingerprint
    change = ChangeRequest.create!(id: ChangeRequest.maximum(:id).to_i + 1, root: "legacy/fleet", title: "Rebuild db-1", state: "waiting_for_approval", plan_hash: fingerprint,
                                   head_sha: "b" * 40, base_sha: main_sha, pr_number: 42, branch: "console/change-1", kind: "rebuild",
                                   files: [ { "write" => values.merge("rebuild" => (ChangeRequest.maximum(:id).to_i + 1).to_s) } ], **ChangeRequest.requested_by(operator))
    expect(change.approve!(actor: operator, plan_hash: fingerprint)).to be(true)
    change
  end

  def apply!(change)
    Runs::ApplyJob.perform_now(change.apply_run.id)
    change.reload
  end

  it "replaces the VM alone, then mounts its volumes in a run that installs its services again once they are mounted" do
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
    fake.join("files/tf-config/projects/fleet/instance_db-1.services.yml").write("docker: {}\n")
    change = apply!(approved(plan))
    expect(change).to have_attributes(state: "applied", services_plan_hash: Runs::ServicesPlan.for("docker: {}\n", merge_sha, nil).fingerprint)
    expect(tool_calls("terraform", "apply").size).to eq(1)
    expect(Run.find_by!(job_type: "volumes").parameters).to eq("tenant" => "legacy/fleet", "instance" => "db-1", "change_request" => change.id)
    expect(Run.where(job_type: "service_install")).to be_empty # not before the volumes are mounted
    expect(lines(change.apply_run)).to include("Mounting db-1's volumes with Ansible, in a run of its own; its services are installed again once they are mounted.")
  end

  it "installs the services again at once for an instance without volumes, and starts nothing without services either" do
    values.delete("volumes")
    change = apply!(approved(plan(after: disks.first(1)).tap { _1["resource_changes"][1]["change"]["before"]["disk"] = disks.first(1) }))
    expect(change).to have_attributes(state: "applied", services_plan_hash: nil)
    expect(Run.where(job_type: %w[volumes service_install])).to be_empty

    FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
    fake.join("files/tf-config/projects/fleet/instance_db-1.services.yml").write("docker: {}\n")
    change.update!(state: "rejected")
    change = apply!(approved(plan(after: disks.first(1)).tap { _1["resource_changes"][1]["change"]["before"]["disk"] = disks.first(1) }))
    expect(Run.find_by!(job_type: "service_install").parameters).to eq("tenant" => "legacy/fleet", "change_request" => change.id)
    expect(lines(change.apply_run)).to include("Installing db-1's services again with Ansible, in a run of its own.")
  end

  it "logs a next step it couldn't start, leaving the rebuild applied" do
    allow(Runs).to receive(:mount_volumes!).and_raise(ActiveRecord::ConnectionTimeoutError)
    change = apply!(approved(plan))
    expect(change.state).to eq("applied")
    expect(lines(change.apply_run)).to include("Couldn't start db-1's next step after the rebuild (ConnectionTimeoutError); Retry it from its run.")
  end

  it "refuses a plan that leaves a volume off the new VM, replaces a volume's file or changes anything else, applying nothing" do
    {
      plan(after: disks.first(1)) => "would rebuild db-1 with other disks (volumes/db-1/data.vmdk would be left off)",
      plan(extra: [ resource("vsphere_virtual_disk.db-1_data", "vsphere_virtual_disk", %w[delete create], { "vmdk_path" => path, "size" => 100 }, { "vmdk_path" => path, "size" => 100 }, module_address: nil) ]) =>
        "The plan would replace volume #{path}, deleting its data: refused.",
      plan(extra: [ resource("module.web.vsphere_virtual_machine.this", "vsphere_virtual_machine", %w[update], { "num_cpus" => 1 }, { "num_cpus" => 2 }, module_address: "module.web") ]) =>
        "a rebuild replaces only db-1's instance, but the plan would also update module.web.vsphere_virtual_machine.this: apply main first, then Plan again"
    }.each do |json, refusal|
      ChangeRequest.where(state: %w[waiting_for_approval applying failed]).update_all(state: "rejected")
      change = apply!(approved(json))
      expect(change).to have_attributes(state: "failed")
      expect(change.failure).to include(refusal)
      expect(tool_calls("terraform", "apply")).to be_empty
    end
  end

  it "refuses a plan that doesn't replace the instance" do
    json = plan
    json["resource_changes"] = json["resource_changes"].reject { _1["type"] == "vsphere_virtual_machine" }
    change = apply!(approved(json))
    expect(change.failure).to include("the plan would update module.db-1, but a rebuild replaces it: nothing was changed")
  end

  it "validates the change's file: written from an image, its marker the change's own id" do
    change = ChangeRequest.new(root: "legacy/fleet", title: "Rebuild db-1", kind: "rebuild", files: [ { "write" => values.merge("rebuild" => "7") } ], **ChangeRequest.requested_by(operator))
    message = "must write the instance's file from an image, its rebuild marker the change's id, for a rebuild"
    expect(change).not_to be_valid
    expect(change.errors[:files]).to include(message)
    change.id = 7
    expect(change).to be_valid
    change.files = [ { "write" => values.except("image_ovf").merge("rebuild" => "7", "disk_label" => "Hard disk 1") } ]
    expect(change).not_to be_valid
    change.files = [ { "write" => values.merge("rebuild" => "7") }, { "delete" => "tf-config/projects/fleet/instance_db-1.services.yml" } ]
    expect(change).not_to be_valid
  end
end
