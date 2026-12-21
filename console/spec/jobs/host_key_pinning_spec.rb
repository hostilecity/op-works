require "rails_helper"

# SSH host keys stay pinned (AnsibleWork; owner, 2026-12-21): every Ansible run checks the pinned key, so a key that
# changed fails it, and only a rebuild's own runs, after the apply that replaced its VM, forget one host's key
# (Runs::AnsibleWork#with_rebuilt_host_key; its runs in volumes_job_spec and service_install_job_spec).
RSpec.describe "SSH host key pinning" do
  let(:app) { Rails.root.join("app") }

  it "checks the pinned key in every Ansible run, and never turns the check off" do
    job = Runs::VolumesJob.new
    args = job.send(:ssh_args, Pathname("/tmp/w"))
    expect(args).to include("-o UserKnownHostsFile=#{Rails.root.join('storage/ssh/known_hosts')}", "-o StrictHostKeyChecking=accept-new")
    sources = app.glob("**/*.rb").map(&:read)
    expect(sources.grep(/StrictHostKeyChecking=(?:no|off)|UserKnownHostsFile=\/dev\/null|ansible_ssh_host_key_checking" => false|HOST_KEY_CHECKING" => "False"/)).to be_empty
  end

  it "forgets a pinned key in one place only" do
    forgetting = app.glob("**/*.rb").select { _1.read.match?(/"ssh-keygen", "-R"/) }
    expect(forgetting.map { _1.relative_path_from(app).to_s }).to eq([ "jobs/runs/ansible_work.rb" ])
    expect(Runs::AnsibleWork.private_instance_methods).to include(:with_rebuilt_host_key)
    callers = app.glob("**/*.rb").select { _1.read.include?("with_rebuilt_host_key(") }.map { _1.relative_path_from(app).to_s }
    expect(callers).to contain_exactly("jobs/runs/ansible_work.rb", "jobs/runs/volumes_job.rb", "jobs/runs/service_install_job.rb")
  end
end
