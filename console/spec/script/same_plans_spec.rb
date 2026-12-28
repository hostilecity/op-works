require "rails_helper"
load Rails.root.join("script/same_plans.rb")

# The proof that two commits plan the same everywhere (TENANT-RAILS), with a real git repository in place of GitHub's.
RSpec.describe SamePlans do
  include_context "terraform stand-ins"

  let(:github) { Pathname(Dir.mktmpdir) }
  let(:out) { StringIO.new }

  after { FileUtils.rm_rf(github) }

  def git(*args)
    out, status = Open3.capture2e({ "GIT_CONFIG_GLOBAL" => "/dev/null" }, "/usr/bin/git", "-c", "user.name=x", "-c", "user.email=x@example.com", "-c", "commit.gpgsign=false", *args, chdir: github.to_s)
    raise out unless status.success?

    out.strip
  end

  def commit(files)
    files.each do |path, content|
      FileUtils.mkdir_p(github.join(path).dirname)
      github.join(path).write(content)
    end
    git("add", "--all")
    git("commit", "--quiet", "--allow-empty", "--message", "x")
    git("rev-parse", "HEAD")
  end

  # What a root's plan says at a commit: the stand-in for terraform shows the file.
  def planned(root, *changes, **rest) = { "tf-config/#{root}/planned.json" => { "terraform_version" => "1.14.0", "complete" => true, "resource_changes" => changes, **rest.stringify_keys }.to_json }

  def acted(address, *actions, after: { "name" => "x" }) = { "address" => address, "mode" => "managed", "type" => "thing", "change" => { "actions" => actions, "before" => nil, "after" => after } }

  before do
    Integration.transaction do
      Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator)
      Integration.for("vsphere_network").change!(settings: { server: "esxi.lan", user: "op-works-net" }, secret: "net-#{'n' * 20}", actor: operator)
    end
    stub_const("SamePlans::WORKSPACES", -> { workspaces })
    stub_const("SamePlans::PLUGIN_CACHE", -> { workspaces.join("plugins") })
    stub_const("SamePlans::PROVIDER_PACKAGES", -> { workspaces.join("packages") })
    git("init", "--quiet", "--initial-branch", "main")
    commit(planned("projects/network").merge(planned("projects/host"), planned("tenants/shop"), planned("tenants/ci", acted("module.old.record", "update"))))
    fake.join("git").write(<<~SH)
      #!/bin/sh
      if [ "$1" = clone ]; then exec /usr/bin/git clone --quiet --depth 1 --branch main "file://#{github}" repo; fi
      exec /usr/bin/git "$@"
    SH
    fake.join("terraform").write(<<~SH)
      #!/bin/sh
      echo "$1 $(basename "$PWD") $*" >> "#{fake}/ran"
      case "$1" in
        plan) if [ -f broken ]; then echo "Error: the token ${TF_VAR_opnsense_api_key} is wrong"; exit 1; fi; exit 2 ;;
        show) cat planned.json ;;
      esac
    SH
  end

  def pull(files)
    git("switch", "--quiet", "--detach")
    commit(files)
    git("update-ref", "refs/pull/7/head", "HEAD")
    git("switch", "--quiet", "main")
  end

  def call(*args) = described_class.new(*args, out:).call

  def said = out.string.lines(chomp: true)

  it "says that nothing changes, with what is in both, and leaves nothing behind" do
    pull("README.md" => "x\n")
    records = -> { [ Run.count, NetworkSetting.count, RunLogLine.count ] }
    expect { expect(call("main", "pull/7/head")).to be(true) }.not_to(change { records.call })
    expect(said.first(2)).to match([ /\ABefore: main, \h{12}\z/, %r{\AAfter: pull/7/head, \h{12}\z} ])
    expect(said.drop(2)).to eq([ "host: the same", "network: the same", "ci: the same, 1 difference in both (update module.old.record)", "shop: the same", "Nothing changes: 4 roots plan the same at both." ])
    expect(workspaces.glob("same-plans-*")).to be_empty
    ran = fake.join("ran").read.lines(chomp: true)
    expect(ran.map { _1.split.first }.uniq).to eq(%w[init plan show])
    expect(ran.grep(/\Aplan/)).to all(include("-lock=false")).and have_attributes(size: 8)
  end

  it "says which root changes, and how, or that a root is only in one of them" do
    pull(planned("projects/network", acted('module.tenant["shop"].thing', "delete", "create")).merge(planned("tenants/new")))
    expect(call("main", "pull/7/head")).to be(false)
    expect(said).to include("network: CHANGES", "  before: no changes to a resource", '  after: delete and create module.tenant["shop"].thing', "NOT the same: 2 of 5 roots, above.")
    expect(said).to include("new: NOT planned: the repository has no root new (tf-config/tenants/new)")
  end

  it "notices a value that changes in what both would do, and a record that only moves" do
    before = git("rev-parse", "HEAD")
    after = commit(planned("tenants/ci", acted("module.old.record", "update", after: { "name" => "y" })).merge(planned("tenants/shop", acted("module.b.thing", "no-op").merge("previous_address" => "module.a.thing"))))
    expect(call(before, after)).to be(false)
    expect(said).to include("ci: CHANGES", "shop: CHANGES", "  after: move module.a.thing to module.b.thing")
  end

  it "takes a plan that fails or isn't whole for no proof, and shows no secret of what was printed" do
    pull({ "tf-config/projects/network/broken" => "x" }.merge(planned("tenants/shop", complete: false)))
    expect(call("main", "pull/7/head")).to be(false)
    expect(said).to include(/\Anetwork: NOT planned: terraform plan exited/, "  Error: the token [opnsense_api_key_key] is wrong", "shop: NOT whole, so nothing says that it is the same", "NOT the same: 2 of 4 roots, above.")
    expect(out.string).not_to include("k" * 20)
  end

  it "compares nothing without two commits, or an integration" do
    [ [], %w[main], %w[main --upload-pack=x], %w[main pull/0/head] ].each { expect(call(*_1)).to be(false) }
    expect(said.uniq).to eq([ "Usage: same_plans.rb <before> <after>, each main, a commit's whole id or pull/<number>/head" ])
    Integration.where(provider: "opnsense").delete_all
    expect(call("main", "main")).to be(false)
    expect(said.last).to eq("Nothing was compared: OPNsense is not set up in Settings, Integrations")
  end
end
