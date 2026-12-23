# A rename's runs (INSTANCE-RENAME), end to end with stand-ins for git, Terraform, Ansible, GitHub, vSphere and Cloudflare:
# web-1 in the new tenant shop, with a volume, PostgreSQL and its backups, a route from the tunnel on edge-1 in tenant ci,
# and a rule on it, becomes shop-1. The SSH host key is a real one in a known_hosts file of the example's own.
RSpec.shared_context "a rename's runs" do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let(:host_key) { "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI#{'B' * 43}" }
  let(:known_hosts) { workspaces.join("known_hosts") }
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:guest) { instance_double(VsphereGuestinfo) }
  let(:addresses) { { "web-1" => "10.27.192.3" } } # what guest tools report, by the VM's name in vSphere
  let(:backups) { { "method" => "pg_dump", "databases" => %w[app], "interval" => "daily", "at" => "03:10" } }
  let(:instance_services) { { "docker" => {}, "postgres" => { "app_user" => "app", "app_databases" => %w[app], "app_password" => { "secret" => "APP_PASSWORD" } }, "backup_agent" => backups } }
  let(:edge_services) { tunnel_services(route("app.example.net", "web-1")) }
  let!(:shop) { new_tenant!("shop", vlan_id: 2701, subnet: "10.27.192.0/28", root_written: true) }
  let!(:ci) { new_tenant!("ci", vlan_id: 2702, subnet: "10.27.193.0/28", root_written: true) }
  let!(:web) { rename_instance!(ipv4: "10.27.192.3") }

  def services_file(tenant, name, services) = Generated::ServicesFile.new(tenant:, name:, services:, catalog:)

  # On main, in the clone's stand-in.
  def main_file(path, content = nil)
    file = fake.join("files", path)
    return FileUtils.rm_f(file) unless content

    FileUtils.mkdir_p(file.dirname)
    file.write(content)
  end

  def on_main?(path) = fake.join("files", path).exist?

  # What terraform show gives in each root from now on: TerraformPlans.
  def plans(shop: rename_plan, network: rename_rules_plan)
    { "shop" => shop, "network" => network }.each { |root, json| fake.join("plan_#{root}.json").write(json.instance_variable_get(:@plan).to_json) }
  end

  def no_plan = plan_of

  # A playbook's answer on one host, by its file and what it is limited to. message: what a task of its own says.
  def ansible_answers(file, host, recap: "ok=2 changed=1 unreachable=0 failed=0", message: nil)
    # As an assertion's result is printed; ansible/tests/test_hostname.py has the role's own.
    said = message ? %(fatal: [#{host}]: FAILED! => {\n    "assertion": "x",\n    "evaluated_to": false,\n    "msg": #{message.to_json}\n}\n) : ""
    fake.join("play_#{file}_#{host}").write("#{said}PLAY RECAP ****\n#{host} : #{recap}\n")
  end

  def fails(file, host, **) = ansible_answers(file, host, recap: "ok=1 changed=0 unreachable=0 failed=1", **)

  def records!(name, found: [])
    stub_request(:get, "https://api.cloudflare.com/client/v4/zones/#{'d' * 32}/dns_records?name=#{name}").to_return(status: 200, body: { result: found }.to_json, headers: { "Content-Type" => "application/json" })
  end

  # Main as the merge leaves it.
  def merged_main(change) = change.reload.file_operations.each { |operation, file| operation == :write ? main_file(file.path, file.content) : main_file(file) }

  def perform(job, run_id, change)
    job.perform_now(run_id)
    change.reload
  end

  def propose(change) = perform(Runs::ProposeJob, Run.where(job_type: "propose").where("parameters->>'change_request' = ?", change.id.to_s).order(:id).last.id, change)

  def proposed(name = "shop-1", dns = nil) = propose(RenameRequest.new(instance: web, name:, dns_label: dns).submit!(actor: operator))

  # Approved, and run. merged: main has its files once it is merged; vSphere has the new name once its root is applied.
  def approved(change = proposed, &before)
    stub_ci(ci_passed, branch: change.branch)
    change.approve!(actor: operator, plan_hash: change.plan_hash) or raise "not approved: #{change.reload.failure}"
    before&.call
    perform(Runs::ApplyJob, change.reload.apply_run_id, change)
  end

  # Planned again and approved, once merged.
  def planned_again(change)
    expect(change.plan_again!(actor: operator)).to be(true)
    propose(change)
    expect(change).to have_attributes(state: "waiting_for_approval", failure: nil)
    approved(change)
  end

  def retried(change)
    expect(change.retry_rename!(actor: operator)).to be(true)
    perform(Runs::ApplyJob, change.reload.apply_run_id, change)
  end

  def applied_roots = tool_calls("terraform", "apply").map { File.basename(_1["dir"]) }

  def playbooks = tool_calls("ansible-playbook").map { |call| [ call["args"].first, call["args"][call["args"].index("--limit") + 1], call["args"].index("--tags")&.then { call["args"][_1 + 1] } ].compact }

  # Those that only check, by file.
  def checks = tool_calls("ansible-playbook").select { _1["args"].include?("--check") }.map { _1["args"].first }

  # Whether GitHub has the pull request as merged, at which head.
  def on_github!(merged:, head: "b" * 40)
    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42")
      .to_return(status: 200, body: { merged:, merge_commit_sha: (merge_sha if merged), state: (merged ? "closed" : "open"), base: { ref: "main" }, head: { sha: head, ref: "console/change-#{ChangeRequest.where(kind: "rename").maximum(:id)}", repo: { full_name: "hostilecity/op-works" } } }.to_json, headers: { "Content-Type" => "application/json" })
  end

  # What the merge does to main and vSphere.
  def merge!(change)
    merged_main(change)
    answer("head", merge_sha)
    addresses["shop-1"] = addresses.delete("web-1") if addresses["web-1"] && !fake.join("apply_fails_shop").exist?
  end

  # The connection each playbook was given.
  def connections = fake.glob("connection_*.json").sort_by { _1.basename.to_s[/\d+/].to_i }.map { JSON.parse(_1.read) }

  def keys_of(host) = known_hosts.exist? ? `ssh-keygen -F #{host} -f #{known_hosts}`.lines.grep_v(/\A#/).map { _1.strip.split(" ", 2).last } : []

  before do
    Integration.transaction do
      Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator)
      Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----", actor: operator)
    end
    StoredCatalog.record!(catalog:, commit_sha: main_sha)
    fake.join("terraform").write(fake.join("terraform").read
      .sub(%{show) cat "#{fake}/plan.json" ;;}, %{show) cat "#{fake}/plan_$(basename "$PWD").json" ;;})
      .sub(%{apply) [ -f "#{fake}/apply_fails" ] && exit 1;}, %{apply) [ -f "#{fake}/apply_fails_$(basename "$PWD")" ] && exit 1;}))
    fake.join("git").write(fake.join("git").read.sub("  push)", "  log) [ ! -f \"#{fake}/log_out\" ] || cat \"#{fake}/log_out\" ;;\n  merge) [ ! -f \"#{fake}/merge_fails\" ] || exit 1 ;;\n  push)"))
    answer("fetch_head", "b" * 40)
    on_github!(merged: false)
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    host = ->(tenant, name, dns = "#{name}-vm.example.net") { { dns => { "instance_tenant" => tenant, "instance_name" => name } } }
    fake.join("inventory_old.json").write({ "_meta" => { "hostvars" => { **host.("shop", "web-1"), **host.("ci", "edge-1") } } }.to_json)
    fake.join("inventory_new.json").write({ "_meta" => { "hostvars" => { **host.("shop", "shop-1"), **host.("ci", "edge-1") } } }.to_json)
    # The inventory is main's: the old name's until the merge.
    { "ansible-inventory" => %(if [ -f ../tf-config/tenants/shop/instance_shop-1.tf ]; then cat "#{fake}/inventory_new.json"; else cat "#{fake}/inventory_old.json"; fi),
      "ansible-playbook" => <<~SH }.each do |tool, body|
        n=$(( $(ls "#{fake}" | grep -c ^connection_) + 1 )); file=$(basename "$1" .yml); prev=
        for a; do case "$a" in @*) cp "${a#@}" "#{fake}/connection_$n.json" ;; esac; [ "$prev" = --limit ] && host=$a; prev=$a; done
        cat "#{fake}/play_${file}_$host"; grep -q "failed=0" "#{fake}/play_${file}_$host"
      SH
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=\"#{fake}/calls\"; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    %w[web-1 shop-1].each { ansible_answers("hostname", "#{_1}-vm.example.net") }
    ansible_answers("playbook", "edge-1-vm.example.net")
    stub_const("Runs::RenameAnsible::KNOWN_HOSTS", -> { known_hosts })
    known_hosts.write("web-1-vm.example.net #{host_key}\n")
    allow(Integrations::Cloudflare).to receive(:zones).and_return([ Struct.new(:name, :id).new("example.net", "d" * 32) ])
    records!("shop-1-vm.example.net")
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
    allow(guest).to receive(:ipv4) { |name| addresses[name] }

    rename_instance!("edge-1", tenant: "ci", values: rename_values("edge-1", "volumes" => []))
    services!("shop", "web-1", instance_services)
    services!("ci", "edge-1", edge_services)
    rules = rules!
    FileUtils.mkdir_p(fake.join("files/ansible"))
    FileUtils.cp_r(Rails.root.join("../ansible/roles"), fake.join("files/ansible"))
    main_file("tf-config/tenants/shop/backend.tf", "terraform {}\n")
    main_file("tf-config/tenants/shop/instance_web-1.tf", Generated::InstanceFile.new(tenant: "shop", **rename_values.symbolize_keys).content)
    main_file("tf-config/tenants/shop/instance_web-1.services.yml", services_file("shop", "web-1", instance_services).content)
    main_file("tf-config/tenants/ci/instance_edge-1.services.yml", services_file("ci", "edge-1", edge_services).content)
    main_file(Generated::TenantAccessFile.path_for("shop"), rules.file_operations.sole.last.content)
    plans
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return do
      merge!(ChangeRequest.where(kind: "rename").last)
      { status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" } }
    end
  end
end
