require "rails_helper"

# An instance's own deploy key (DEPLOY-KEY-INSTANCE): what is taken for one, the change that gives it, and its record.
RSpec.describe InstanceKey do
  let(:operator) { create(:operator, email: "jane@example.com") }
  let!(:tenant) { new_tenant!("shop", root_written: true) }
  let(:web) { Instance.create!(tenant: "shop", name: "web-1", address: "module.web-1", in_git: true, in_state: true, power_state: "on") }
  let(:key) { { "public_key" => public_key, "by" => "jane@example.com", "at" => "2026-12-28T15:30:00Z", "pasted" => true } }

  before { travel_to Time.utc(2026, 12, 28, 15, 30) }

  def refusal
    yield
    nil
  rescue SshKey::Refused => e
    e.message
  end

  it "takes a public half with who made or pasted it, and never the console's own key or one that is on every instance" do
    expect(described_class.made("#{public_key} jane@laptop", actor: operator)).to eq(key)
    expect(described_class.made(public_key, actor: operator, fingerprint: console_key)).to eq(key.except("pasted"))
    expect(refusal { described_class.made(public_key, actor: operator, fingerprint: console_key(:second)) }).to eq("The key didn't arrive as it was made. Try again")
    vm_access!(:second)
    expect(refusal { described_class.made(public_key(:second), actor: operator) }).to eq("That is the console's own key")
    SshKey.create!(kind: "personal", name: "laptop", public_key:, fingerprint: console_key)
    expect(refusal { described_class.made(public_key, actor: operator) }).to eq("That key is laptop, which is on every instance already")
  end

  it "is asked for once, in a change that holds the instance, and compared with no other instance's" do
    Instance.create!(tenant: "shop", name: "web-2", address: "module.web-2", in_git: true, in_state: true, deploy_key: { "public_key" => public_key, "fingerprint" => console_key })
    change = described_class.propose!(instance: web, key:, actor: operator)
    expect(change).to have_attributes(kind: "deploy_key", root: "shop", instance_name: "web-1", paths: %w[tf-config/tenants/shop/instance_web-1.deploy.pub], recorded_paths: change.paths)
    expect([ ChangeTitle.new(change).now, ChangeRequest.pending_for(web), web.deploy_key_change ]).to eq([ "Add web-1's deploy key", change, change ])
    ask = -> { described_class.propose!(instance: web, key:, actor: operator) }
    expect(refusal(&ask)).to eq("Change ##{change.id} is open: finish it first")
    change.update_columns(state: "rejected")
    allow(ChangeRequest).to receive(:propose!).and_raise(ChangeRequest::Held, "The shop project is held by move #7 (web-1): resume or finish it first.")
    expect(refusal(&ask)).to include("held by move #7")
    web.update!(deploy_key: { "public_key" => public_key, "fingerprint" => console_key })
    expect(refusal(&ask)).to eq("web-1's deploy key is another by now. Reload the page")
    web.update!(deploy_key: nil, in_state: false)
    expect(refusal(&ask)).to eq("web-1 isn't in git and in Terraform's state yet")
  end

  it "is replaced in one change, by a page that showed it, once the last one is on" do
    web.update!(deploy_key: { "public_key" => public_key, "fingerprint" => console_key }, ssh_keys: [ { "fingerprint" => console_key } ])
    ask = ->(pair, replaces = console_key) { described_class.propose!(instance: web, key: key.merge("public_key" => public_key(pair)), actor: operator, replaces:) }
    expect(refusal { ask.(:second, console_key(:third)) }).to eq("web-1's deploy key is another by now. Reload the page")
    expect(refusal { ask.(:first) }).to eq("That is web-1's deploy key already")
    web.update!(ssh_keys: [], power_state: "off")
    expect(refusal { ask.(:second) }).to eq("web-1's last change of its key goes on first")
    web.update!(power_state: "on")
    run = Runs.put_keys!(tenant: "shop", actor: operator)
    expect(refusal { ask.(:second) }).to eq("web-1's last change of its key goes on first")
    run.update_columns(state: "succeeded")
    change = ask.(:second)
    expect([ change.replaces_key, ChangeTitle.new(change).now, change.title ]).to eq([ console_key, "Replace web-1's deploy key", "Replace web-1's deploy key" ])
    list = ->(name) { { "old_keys" => { "tenant" => "shop", "name" => name, "keys" => [ { "fingerprint" => console_key, "on" => "2026-12-28" } ] } } }
    change.files = [ change.files.first, list.("web-1") ]
    expect(change).to be_valid
    expect(change.recorded_paths).to eq(change.paths)
    change.files = [ change.files.first, list.("web-2") ]
    expect(change.tap(&:valid?).errors[:files]).to include("must be one instance's deploy key, then those that were taken off it")
  end

  it "isn't owed to come off where it is the owner's or the console's own by now" do
    web.update!(deploy_key: nil, old_deploy_keys: [ console_key, console_key(:second) ], ssh_keys: [ { "fingerprint" => console_key }, { "fingerprint" => console_key(:second) } ])
    expect(web.old_key_works?).to be(true)
    vm_access!(:second)
    expect(web.old_key_works?).to be(true)
    SshKey.create!(kind: "personal", name: "laptop", public_key:, fingerprint: console_key)
    expect(web.old_key_works?).to be(false)
  end

  it "stays off an instance it was taken off, though it was the tenant's" do
    SshKey.create!(kind: "deploy", tenant: "shop", name: "shop", public_key:, fingerprint: console_key)
    web.update!(ssh_keys: [ { "fingerprint" => console_key } ], old_deploy_keys: [ console_key ])
    described_class.carry_over!("shop")
    expect(web.reload.deploy_key).to be_nil
    web.update!(old_deploy_keys: [])
    described_class.carry_over!("shop")
    expect(web.reload.deploy_key).to be_present
  end

  describe "in a change" do
    def instance_file(name) = { "write" => { "name" => name, "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" } }

    def change(kind = "request", *files, **) = ChangeRequest.new(root: "shop", kind:, title: "x", state: "proposing", files: [ instance_file("web-1"), *files ], **ChangeRequest.requested_by(operator), **)

    it "is one more file of a request or a rebuild, its own instance's, once, and of nothing else" do
      file = described_class.file(tenant: "shop", name: "web-1", key:)
      made = change("request", file)
      expect(made).to be_valid
      expect([ made.paths, made.recorded_paths ]).to all(eq(%w[tf-config/tenants/shop/instance_web-1.tf tf-config/tenants/shop/instance_web-1.deploy.pub]))
      expect(change("rebuild", file, id: 7).tap { _1.files.first["write"]["rebuild"] = "7" }).to be_valid
      expect(change("request", file, file)).not_to be_valid
      new_tenant!("blog", root_written: true)
      others = [ change("resize", file), change("request", described_class.file(tenant: "blog", name: "web-1", key:)), change("request", described_class.file(tenant: "shop", name: "web-2", key:)) ]
      others.each { expect(_1.tap(&:valid?).errors[:files]).to include("can only give the instance it makes its deploy key, once") }
    end

    it "still gives a tenant's key where one from before asked for it, or was approved with it" do
      old = change("request", { "deploy_key" => { "tenant" => "shop", "public_key" => public_key } })
      expect(old).to be_valid
      expect([ old.instance_key, old.gives_tenant_key?, old.paths.last ]).to eq([ nil, true, "tf-config/generated/ssh_keys/shop.tfvars" ])
      expect(change("request", ssh_keys: [ { "name" => "shop", "kind" => "deploy" } ]).gives_tenant_key?).to be(true)
      expect([ change("request", ssh_keys: [ { "name" => "its deploy key", "kind" => "deploy" } ]), change("resize", ssh_keys: [ { "name" => "shop", "kind" => "deploy" } ]), change ].map(&:gives_tenant_key?)).to all(be(false))
    end
  end

  it "is written by the rebuild of an instance that had its tenant's, until main has it, and one that nobody made stops the rebuild" do
    web.update!(deploy_key: { **key, "fingerprint" => console_key })
    expect(described_class.files_for(web)).to eq([ described_class.file(tenant: "shop", name: "web-1", key:) ])
    web.update!(deploy_key: web.deploy_key.merge("main_at" => "2026-12-28T15:30:00Z"))
    expect(described_class.files_for(web)).to eq([])
    web.update!(deploy_key: web.deploy_key.merge("stranger" => true))
    allow_any_instance_of(RebuildRequest).to receive(:refusal).and_return(nil)
    expect(RebuildRequest.new(instance: web).tap(&:valid?).errors[:base]).to include("Nobody made web-1's deploy key in this console: look at it in its Settings first")
    described_class.keep!(web, actor: operator)
    described_class.keep!(web, actor: operator)
    expect(web.reload.deploy_key).to include("by" => "jane@example.com", "pasted" => true).and(satisfy { !_1.key?("stranger") })
    expect(AuditEvent.where(action: Audit::Actions::INSTANCE_KEY_KEPT).sole.changeset).to eq("fingerprint" => console_key)
  end
end
