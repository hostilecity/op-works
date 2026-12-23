require "rails_helper"

# SSH host keys stay pinned (AnsibleWork; owner, 2026-12-21; review of #359): every Ansible run checks the pinned key in
# the shared file, so a key that changed fails it. Only a rebuild's own volumes run, after its apply marked the change,
# pins the new VM's key in a file of its own and, once that run finished, replaces that one host's line
# (Runs::AnsibleWork#with_rebuilt_host_key; its runs in volumes_job_spec).
RSpec.describe "SSH host key pinning" do
  let(:app) { Rails.root.join("app") }

  it "checks the pinned key in every Ansible run, and never turns the check off" do
    job = Runs::VolumesJob.new
    args = job.send(:ssh_args, Pathname("/tmp/w"))
    expect(args).to include("-o UserKnownHostsFile=#{Rails.root.join('storage/ssh/known_hosts')}", "-o StrictHostKeyChecking=accept-new")
    sources = app.glob("**/*.rb").map(&:read)
    expect(sources.grep(/StrictHostKeyChecking=(?:no|off)|UserKnownHostsFile=\/dev\/null|ansible_ssh_host_key_checking" => false|HOST_KEY_CHECKING" => "False"/)).to be_empty
  end

  it "replaces a pinned key in one place only, from the rebuild's volumes run alone; a rename moves one to its new name (INSTANCE-RENAME)" do
    forgetting = app.glob("**/*.rb").select { _1.read.match?(/"ssh-keygen", "-R"/) }
    expect(forgetting.map { _1.relative_path_from(app).to_s }).to contain_exactly("jobs/runs/ansible_work.rb", "jobs/runs/rename_ansible.rb")
    expect(Runs::AnsibleWork.private_instance_methods).to include(:with_rebuilt_host_key)
    callers = app.glob("**/*.rb").select { _1.read.include?("with_rebuilt_host_key(") }.map { _1.relative_path_from(app).to_s }
    expect(callers).to contain_exactly("jobs/runs/ansible_work.rb", "jobs/runs/volumes_job.rb")
    own_file = app.glob("**/*.rb").select { _1.read.include?("@first_contact_hosts =") }.map { _1.relative_path_from(app).to_s }
    expect(own_file).to eq([ "jobs/runs/ansible_work.rb" ])
  end

  # One run may go to several instances (Runs::RenameAnsible's tunnels).
  describe "after a change of a DNS name" do
    let(:job) { Runs::VolumesJob.new }
    let(:dir) { Pathname(Dir.mktmpdir) }

    before do
      new_tenant!("shop", interface_identifier: "opt9", root_written: true)
      inventory = { "_meta" => { "hostvars" => %w[web-1 db-1].to_h { |name| [ "#{name}-vm.example.net", { "instance_tenant" => "shop", "instance_name" => name } ] } } }.to_json
      allow(job).to receive_messages(ansible_env: {}, ansible: instance_double(Runs::Command).tap { |tool| allow(tool).to receive(:run) { |*, stdout_to:, **| File.write(stdout_to, inventory) } })
      ChangeRequest.new(root: "shop", title: "Change web-1's DNS name", kind: "rename", renamed_from: "web-1", state:, target_path: "tf-config/tenants/shop/instance_web-1.tf", merged_at: Time.current, merge_sha: "d" * 40,
                        rename_facts: { "dns" => [ "old.example.net", "web-1-vm.example.net" ] }, files: [ { "write" => { "name" => "web-1" } } ], **ChangeRequest.requested_by(Audit::SYSTEM)).save!(validate: false)
    end

    after { FileUtils.rm_rf(dir) }

    def strict_for(name, **)
      job.send(:ansible_host, instance_double(RunLog), dir, "shop", name, **)
      job.send(:ssh_args, dir)[/StrictHostKeyChecking=\S+/]
    end

    context "when it is done" do
      let(:state) { "applied" }

      it "takes only that instance's pinned key, and goes by the usual rule for the next one" do
        expect([ strict_for("web-1"), strict_for("db-1"), strict_for("web-1") ]).to eq(%w[StrictHostKeyChecking=yes StrictHostKeyChecking=accept-new StrictHostKeyChecking=yes])
      end
    end

    context "when it isn't" do
      let(:state) { "failed" }

      it "keeps every run out but the rename's own" do
        expect { strict_for("web-1") }.to raise_error(Runs::Failure, /Finish web-1's rename first/)
        expect { strict_for("web-1", renaming: true) }.not_to raise_error
        expect(strict_for("db-1")).to eq("StrictHostKeyChecking=accept-new")
      end
    end
  end
end
