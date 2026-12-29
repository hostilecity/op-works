require "rails_helper"

# An approved change once main has moved (FR-S.2; owner, 2026-12-26), with a real git repository in place of GitHub's: its
# merges are real ones, and what main changed is git's own answer (Runs::MainMoved).
RSpec.describe Runs::MainMoved do
  include_context "terraform stand-ins"

  let(:github) { Pathname(Dir.mktmpdir) }

  after { FileUtils.rm_rf(github) }

  def git(*args)
    out, status = Open3.capture2e({ "GIT_CONFIG_GLOBAL" => "/dev/null" }, "/usr/bin/git", "-c", "user.name=x", "-c", "user.email=x@example.com", "-c", "commit.gpgsign=false", *args, chdir: github.to_s)
    raise out unless status.success?

    out.strip
  end

  def write(files)
    files.each do |path, content|
      next github.join(path).delete unless content

      FileUtils.mkdir_p(github.join(path).dirname)
      github.join(path).write(content)
    end
    git("add", "--all")
    git("commit", "--quiet", "--message", "x")
    git("rev-parse", "HEAD")
  end

  def tenants(*names) = Generated::TenantsFile.new(entries: names.each_with_index.map { |name, i| { tenant: name, name: "t_#{name}", posture: "protected", vlan: 2700 + i, subnet: "10.27.#{i}.0/28", gateway: "10.27.#{i}.1", pool: %w[a b], parent: "vmx0", vswitch: "vs0", interface: "opt#{i + 5}" } }).content

  TENANTS = Generated::TenantsFile::PATH

  before do
    git("init", "--quiet", "--initial-branch", "main")
    %w[shop ci].each_with_index { |name, i| new_tenant!(name, vlan_id: 2701 + i, subnet: "10.27.19#{i}.0/28", root_written: true) }
    write(%w[shop ci].to_h { [ "tf-config/tenants/#{_1}/providers.tf", %(p = try(var.tenants["#{_1}"].interface, null)\n) ] }
      .merge(%w[shop ci].to_h { [ "tf-config/tenants/#{_1}/instance_old.tf", "old\n" ] })
      .merge("tf-config/modules/vm/main.tf" => "vm\n", "tf-config/shared.tfvars" => "a = 1\n", "tf-config/generated/ssh_keys.tfvars" => personal_keys_file, TENANTS => tenants("shop", "ci"), "ansible/roles/docker/tasks/main.yml" => "[]\n",
             "tf-config/projects/network/main.tf" => "n\n", "README.md" => "x\n"))
    fake.join("git").write(<<~SH)
      #!/bin/sh
      if [ "$1" = clone ]; then exec /usr/bin/git clone --quiet --depth 50 --branch main "file://#{github}" repo; fi
      exec /usr/bin/git "$@"
    SH
    fake.join("terraform").write(<<~SH)
      #!/bin/sh
      case "$1" in
        plan) exit 2 ;;
        show) cat "#{fake}/plan_$(basename "$PWD").json" ;;
        apply) basename "$PWD" >> "#{fake}/applied" ;;
      esac
    SH
    %w[shop ci].each { plans(_1) }
  end

  def plans(root, json = fleet_plan_with("old", "delete")) = answer("plan_#{root}.json", json.to_json)

  def plan(root) = Runs::TerraformPlan.parse(fake.join("plan_#{root}.json").read)

  def applied = fake.join("applied").exist? ? fake.join("applied").read.split : []

  # The change on its branch, planned and waiting for approval, as the propose run leaves it. files: what its branch changes.
  def proposed(root, number, kind: "retire", files: { "tf-config/tenants/#{root}/instance_old.tf" => nil }, change_files: nil)
    base = git("rev-parse", "main")
    git("switch", "--quiet", "--create", "console/change-#{number}")
    head = write(files)
    git("switch", "--quiet", "main")
    change = ChangeRequest.create!(root:, title: "Retire old", kind:, state: "proposing", pr_number: number, branch: "console/change-#{number}",
                                   files: change_files || files.map { |path, _| { "delete" => path } }, **ChangeRequest.requested_by(operator))
    change.waiting_on!(plan_run: nil, plan: plan(root), head_sha: head, base_sha: base)
    stub_ci(ci_passed, branch: change.branch, head:)
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/#{number}/merge").to_return do
      git("merge", "--quiet", "--no-ff", "--message", "Merge", change.branch)
      { status: 200, body: { merged: true, sha: git("rev-parse", "main") }.to_json, headers: { "Content-Type" => "application/json" } }
    end
    change
  end

  def approve(change) = change.approve!(actor: operator, plan_hash: change.plan_hash) || raise("not approved")

  def apply(change)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  def log(change) = lines(change.apply_run)

  # An approved change, main changed by someone else's files before it is merged. Returns it once it ran.
  def after(files, **)
    change = proposed("shop", 1, **)
    write(files)
    approve(change)
    apply(change)
  end

  def same_plan = AuditEvent.where(action: "change_request.same_plan")

  ASKS = "main moved after the approved plan: nothing was applied, and the new plan waits for approval".freeze

  it "finishes two changes in different tenants, approved together, with one approval each" do
    shop, ci = proposed("shop", 1), proposed("ci", 2)
    [ shop, ci ].each { approve(_1) }
    expect([ shop, ci ].map { apply(_1).state }).to eq(%w[applied applied])
    expect(applied).to eq(%w[shop ci])
    expect(AuditEvent.where(action: "change_request.approved").count).to eq(2)

    # The first found main where it was; the second says that it had moved, in its log and in the activity record.
    expect(log(shop).grep(/moved/)).to eq([])
    main = git("rev-parse", "main")
    expect(log(ci)).to include("Main had moved since the approval, from #{ci.approved_head_sha.first(7)} to #{main.first(7)}. Its new plan is the one that was approved, so the change goes on.")
    expect(same_plan.sole).to have_attributes(actor_type: "system", target_id: ci.id, changeset: { "commit" => [ ci.approved_head_sha, main ], "plan_hash" => ci.approved_plan_hash })
  end

  it "asks again for the second when its plan isn't the approved one any more" do
    shop, ci = proposed("shop", 1), proposed("ci", 2)
    [ shop, ci ].each { approve(_1) }
    apply(shop)
    other = fleet_plan_with("old", "delete")
    other["resource_changes"] << { "address" => "module.sandbox.cloudflare_record.this", "mode" => "managed", "type" => "cloudflare_record", "change" => { "actions" => [ "create" ], "after" => { "name" => "x" } } }
    plans("ci", other)
    expect(apply(ci)).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil, head_sha: git("rev-parse", "main"), plan_exact_hash: plan("ci").exact_fingerprint)
    expect(applied).to eq(%w[shop])
    expect(log(ci).last(2)).to eq([ "Main had moved since the approval, and its plan isn't the approved one.", "Failed: #{ASKS}" ])
    expect(same_plan).to be_empty

    approve(ci) # merged by now: main moves again, elsewhere, and this approval stands too
    write("README.md" => "y\n")
    expect(apply(ci).state).to eq("applied")
    expect(same_plan.count).to eq(1)
  end

  it "goes on when a tenant was made meanwhile, and when main moved right after the merge" do
    change = after({ TENANTS => tenants("shop", "ci", "web"), "tf-config/tenants/web/providers.tf" => "new\n", "tf-config/projects/network/main.tf" => "n2\n", "console/app/a.rb" => "1\n", "ansible/roles/docker/tasks/main.yml" => "[1]\n" })
    expect(change.state).to eq("applied")
    change = proposed("ci", 2)
    approve(change)
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/2/merge").to_return do
      git("merge", "--quiet", "--no-ff", "--message", "Merge", change.branch)
      merge = git("rev-parse", "main")
      write("README.md" => "after the merge\n")
      { status: 200, body: { merged: true, sha: merge }.to_json, headers: { "Content-Type" => "application/json" } }
    end
    expect(apply(change).state).to eq("applied")
  end

  it "asks again when main changed anything the plan is made from, whatever the plan says" do
    { "tf-config/tenants/shop/instance_web.tf" => "its own root", "tf-config/tenants/shop/.terraform.lock.hcl" => "its providers", "tf-config/modules/vm/main.tf" => "a module",
      "tf-config/shared.tfvars" => "the shared values", "tf-config/tenants/shop/instance_web.deploy.pub" => "an instance's deploy key", "ansible/roles/volumes/files/opw-volume.sh" => "cloud-init's script" }.each_with_index do |(path, what), i|
      change = proposed("shop", i + 1, files: { "tf-config/tenants/shop/instance_old.tf" => "gone #{i}\n" })
      write(path => "changed #{i}\n")
      approve(change)
      expect(apply(change).state).to eq("waiting_for_approval"), what
      change.update_columns(state: "rejected")
      expect(log(change).last(2)).to eq([ "Main had moved since the approval, and #{path} changed.", "Failed: #{ASKS}" ])
    end
    expect(applied).to be_empty
  end

  it "asks again when its tenant's deploy key changed, for a change that still gives its instance that one" do
    allow_any_instance_of(ChangeRequest).to receive(:gives_tenant_key?).and_return(true) # rubocop:disable RSpec/AnyInstance
    expect(after({ "tf-config/generated/ssh_keys/shop.tfvars" => "changed\n" }).state).to eq("waiting_for_approval")
  end

  it "asks again when its own tenant's entry changed, or the root reads more of the tenants file than that" do
    moved = tenants("shop", "ci").sub("opt5", "opt9")
    expect(after({ TENANTS => moved }).state).to eq("waiting_for_approval")
    write("tf-config/tenants/ci/variables.tf" => "x = keys(var.tenants)\n")
    change = proposed("ci", 2)
    write(TENANTS => tenants("shop", "ci", "web"))
    approve(change)
    expect(apply(change).state).to eq("waiting_for_approval")
    expect(log(change)).to include("Main had moved since the approval, and #{TENANTS} changed.")
  end

  # Tenants with rails (TENANT-RAILS, ADR 0026), whose entries have their keys.
  describe "with rails" do
    def entry(tenant, posture, i, **said) = { key: "#{tenant}/#{posture}", tenant:, name: "t_#{tenant}_#{posture}", alias: "opw_#{tenant}_#{i}", posture:, vlan: 2900 + i, subnet: "10.29.#{i}.0/28", gateway: "10.29.#{i}.1", pool: %w[a b], parent: "vmx0", vswitch: "vs0", interface: "opt#{i + 20}", **said }

    def with_rails(*rails) = Generated::TenantsFile.new(entries: Generated::TenantsFile.new(entries: %w[ci shop].each_with_index.map { |name, i| { tenant: name, name: "t_#{name}", posture: "protected", vlan: 2700 + i, interface: "opt#{i + 5}" } }).entries + rails).content

    before { write(TENANTS => with_rails(entry("shop", "private", 1))) }

    it "goes on when another tenant's rail came, changed or went" do
      [ [ entry("ci", "public", 2) ], [ entry("ci", "public", 2, interface: "opt99") ], [] ].each_with_index do |others, i|
        change = proposed("shop", i + 1, files: { "tf-config/tenants/shop/instance_old.tf" => "gone #{i}\n" })
        write(TENANTS => with_rails(entry("shop", "private", 1), *others))
        approve(change)
        expect(apply(change).state).to eq("applied"), "case #{i}: #{log(change).last(2)}"
      end
    end

    it "asks again when one of its own came, changed or went, whichever of its networks the root reads" do
      own = entry("shop", "private", 1)
      { "came" => [ own, entry("shop", "public", 3) ], "changed" => [ own.merge(interface: "opt99") ], "went" => [] }.each_with_index do |(what, rails), i|
        write(TENANTS => with_rails(own), "README.md" => "#{what}\n")
        change = proposed("shop", i + 1, files: { "tf-config/tenants/shop/instance_old.tf" => "gone #{i}\n" })
        write(TENANTS => with_rails(*rails))
        approve(change)
        expect(apply(change).state).to eq("waiting_for_approval"), what
        expect(log(change)).to include("Main had moved since the approval, and #{TENANTS} changed."), what
        change.update_columns(state: "rejected")
      end
    end

    it "goes on for a root that reads several of its own, and asks for one that reads another's or loops over them" do
      { %(a = var.tenants["shop/private"].name\nb = var.tenants["shop"].name\n) => "applied", %(a = var.tenants["shop-2/private"].name\n) => "waiting_for_approval",
        %(a = var.tenants["shop/dmz"].name\n) => "waiting_for_approval", %(a = [for k, v in var.tenants : v.name]\n) => "waiting_for_approval" }.each_with_index do |(text, state), i|
        write("tf-config/tenants/shop/providers.tf" => text)
        change = proposed("shop", i + 1, files: { "tf-config/tenants/shop/instance_old.tf" => "gone #{i}\n" })
        write(TENANTS => with_rails(entry("shop", "private", 1), entry("ci", "public", i + 4)))
        approve(change)
        expect(apply(change).state).to eq(state), text
        change.update_columns(state: "rejected") unless state == "applied"
      end
    end

    # Whatever isn't certain to be another tenant's counts, so that it is never passed over.
    it "counts an entry that it can't read, or that says two tenants" do
      theirs = with_rails(entry("shop", "private", 1), entry("ci", "public", 2))
      [ [ "ci/public", "ci/dmz" ], [ "ci/public", "CI/public" ], [ %(tenant    = "ci"), %(tenant    = "shop") ], [ %(tenant    = "ci"), %(tenant    = var.x) ], [ %(    tenant    = "ci"\n), "" ],
        [ %("ci" = {\n), %("ci" = {\n    tenant = "shop"\n) ] ].each_with_index do |(from, to), i|
        write(TENANTS => theirs, "README.md" => "#{to}\n")
        change = proposed("shop", i + 1, files: { "tf-config/tenants/shop/instance_old.tf" => "gone #{i}\n" })
        expect(theirs).to include(from)
        write(TENANTS => theirs.sub(from, to))
        approve(change)
        expect(apply(change).state).to eq("waiting_for_approval"), to
        change.update_columns(state: "rejected")
      end
    end
  end

  it "asks again when a file of its own was changed on main, in whichever folder" do
    own = "tf-config/projects/network/access_old.tf"
    shop, ci = [ proposed("shop", 1), proposed("ci", 2) ].each { approve(_1) }
    allow_any_instance_of(ChangeRequest).to receive(:file_operations).and_return([ [ :delete, own ] ]) # rubocop:disable RSpec/AnyInstance
    allow_any_instance_of(ChangeRequest).to receive(:files_are_generated_files) # rubocop:disable RSpec/AnyInstance
    write("tf-config/projects/network/main.tf" => "beside it\n")
    expect(apply(shop).state).to eq("applied")
    write(own => "rule\n")
    expect(apply(ci).state).to eq("waiting_for_approval")
    expect(log(ci)).to include("Main had moved since the approval, and #{own} changed.")
  end

  it "asks again when ansible/ changed, for a change that Ansible goes on with, a resize's filesystem say" do
    plans("shop", fleet_plan_with("old", "update"))
    values = { "name" => "old", "num_cpus" => 2, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" }
    path = "tf-config/tenants/shop/instance_old.tf"
    change = proposed("shop", 1, kind: "resize", files: { path => "new\n" }, change_files: [ { "write" => values } ])
    write("ansible/roles/docker/tasks/main.yml" => "[1]\n")
    change.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true)
    expect(apply(change).state).to eq("waiting_for_approval")
    expect(log(change)).to include("Main had moved since the approval, and ansible/roles/docker/tasks/main.yml changed.")
    write("README.md" => "z\n")
    change.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true)
    write("README.md" => "zz\n")
    expect(apply(change).state).to eq("applied")
  end

  # A tunnel's routes get their addresses from the instance files they point to, in any tenant (ansible/inventory.py).
  it "asks again when another tenant's instance file changed, for a request or a rebuild whose services include a tunnel" do
    job = Runs::ApplyJob.new(0)
    changed = lambda do |kind, services|
      change = proposed("shop", 1, files: { "tf-config/tenants/shop/instance_edge.tf" => "edge\n", "tf-config/tenants/shop/instance_edge.services.yml" => services })
      change.assign_attributes(kind:, approved_head_sha: change.head_sha, files: [ { "write" => { "name" => "edge" } } ])
      allow(change).to receive_messages(instance_name: "edge", file_operations: [])
      git("merge", "--quiet", "--no-ff", "--message", "Merge", change.branch)
      main = write("tf-config/tenants/ci/instance_old.tf" => "#{kind} #{services.inspect}\n")
      workspace = Pathname(Dir.mktmpdir(nil, workspaces))
      git("clone", "--quiet", github.to_s, workspace.join("repo").to_s)
      log = instance_double(RunLog)
      allow(job).to receive_messages(git: instance_double(Runs::Command).tap { |tool| allow(tool).to receive(:run) { |argv, chdir:, stdout_to:, **| system(*argv, chdir:, out: stdout_to) && 0 } }, base_env: {})
      job.send(:moved_inputs, change, main, log, workspace)
    ensure
      change.destroy!
      git("reset", "--quiet", "--hard", "main~2")
      git("branch", "--quiet", "--delete", "--force", "console/change-1")
    end
    %w[request rebuild].each do |kind|
      expect(changed.call(kind, "cloudflare_tunnel: {}\n")).to eq([ "tf-config/tenants/ci/instance_old.tf" ]), kind
      expect(changed.call(kind, "docker: {}\n")).to eq([]), kind
      expect(changed.call(kind, nil.to_s)).to eq([ "tf-config/tenants/ci/instance_old.tf" ]), "#{kind}, a file that says nothing"
      expect(changed.call(kind, "{ not: yaml\n")).to eq([ "tf-config/tenants/ci/instance_old.tf" ]), "#{kind}, a file that can't be read"
    end
    expect(changed.call("resize", "cloudflare_tunnel: {}\n")).to eq([])
  end

  it "asks again when git can't compare the two, and for a plan from before this was kept" do
    change = proposed("shop", 1)
    write("README.md" => "y\n")
    approve(change)
    change.update_columns(approved_head_sha: "9" * 40, merge_sha: git("rev-parse", "main"), merged_at: Time.current)
    expect(apply(change).state).to eq("waiting_for_approval")
    expect(log(change)).to include("Main had moved since the approval, and what changed can't be told: the approved plan's commit isn't in main's last 50 commits.")

    change = proposed("ci", 2)
    write("README.md" => "z\n")
    change.update_columns(plan_exact_hash: nil)
    approve(change)
    expect(apply(change).state).to eq("waiting_for_approval")
  end

  it "asks again when only what the fingerprint leaves out differs, a record that moves say" do
    change = proposed("shop", 1)
    approved = plan("shop").fingerprint
    plans("shop", fleet_plan_with("old", "delete").tap { |json| json["resource_changes"] << { "address" => "a.new", "previous_address" => "a.old", "mode" => "managed", "type" => "cloudflare_record", "change" => { "actions" => [ "no-op" ] } } })
    expect(plan("shop").fingerprint).to eq(approved)
    write("README.md" => "y\n")
    approve(change)
    expect(apply(change).state).to eq("waiting_for_approval")
    expect(applied).to be_empty
  end

  it "asks as before about a power-off nobody was asked about, though the plan is the same" do
    plans("shop", fleet_plan_with("old", "delete").tap do |json|
      json["resource_changes"] << { "address" => "module.web.vsphere_virtual_machine.this", "module_address" => "module.web", "mode" => "managed", "type" => "vsphere_virtual_machine",
                                    "change" => { "actions" => [ "update" ], "before" => { "num_cpus" => 1 }, "after" => { "num_cpus" => 8 } } }
    end)
    change = proposed("shop", 1)
    change.update_columns(needs_power_off: false)
    write("README.md" => "y\n")
    approve(change)
    expect(apply(change).state).to eq("waiting_for_approval")
    expect(log(change).last).to eq("Failed: the plan would power off web, which the approval didn't ask about: nothing was applied, and the new plan waits for approval")
    expect(same_plan).to be_empty
  end
end
