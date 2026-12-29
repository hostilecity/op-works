require "rails_helper"

# A tenant's deploy key and the personal ones (SSH-KEYS): what is taken, and when one may take another's place.
RSpec.describe SshKey do
  let(:operator) { create(:operator, email: "jane@example.com") }
  let!(:tenant) { new_tenant!("shop", root_written: true, deploy_key_not_needed: false) }

  def make!(key = public_key, **) = described_class.make!(tenant:, public_key: key, actor: operator, **)

  def refusal(...)
    make!(...)
    nil
  rescue SshKey::Refused => e
    e.message
  end

  it "saves the public half alone, with who made it, and answers the same press with the same key" do
    key = make!("  #{public_key} jane@laptop\n", fingerprint: console_key)
    expect(key).to have_attributes(kind: "deploy", tenant: "shop", name: "shop", public_key:, fingerprint: console_key, made_by_label: "jane@example.com", main_at: nil, used_at: nil)
    expect([ make!, described_class.count ]).to eq([ key, 1 ])
    expect(AuditEvent.where(action: Audit::Actions::DEPLOY_KEY_MADE).sole.changeset.to_json).to include(console_key)
  end

  it "takes no private key, none that is weak or isn't one, and says nothing of what was typed" do
    secret = VmAccessSupport.pair(:first).first
    expect(refusal(secret)).to eq("That's a private key. It wasn't kept. Paste the one that ends in .pub")
    not_one = "That isn't a public key. Paste the whole line, such as ssh-ed25519 AAAA…"
    [ "", nil, "hunter2 hunter2", secret.lines[1], public_key.split.first, "#{public_key[0..40]}", "ssh-ed25519 !!!", %(command="x" #{public_key}), "#{public_key}\n#{public_key(:second)}",
      "ssh-rsa #{public_key.split.last}", "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 3, "abc" ].pack("Na*Na*") ].pack('m0')}" ].each { expect(refusal(_1)).to eq(not_one), _1.to_s.first(20) }
    expect(refusal("ssh-dss AAAAB3NzaC1kc3M=")).to eq("Ssh-dss keys aren't accepted: use Ed25519")
    wire = ->(*fields) { [ fields.map { [ _1.bytesize, _1 ].pack("Na*") }.join ].pack("m0") }
    expect(refusal("ssh-rsa #{wire.("ssh-rsa", "\x01\x00\x01", "\xFF".b * 128)}")).to match(/\AA 1024-bit RSA key is too weak/)
    expect(refusal("ssh-rsa #{wire.("ssh-rsa", "\x01\x00\x01", "\xFF".b * 2048)}")).to eq("That key is too long: use Ed25519")
    expect(refusal(fingerprint: console_key(:second))).to eq("The key didn't arrive as it was made. Try again")
    expect(described_class.count).to eq(0)
  end

  it "takes a key once: another tenant's, a personal one and the console's own are refused" do
    vm_access!(:second)
    expect(refusal(public_key(:second))).to eq("That is the console's own key")
    described_class.create!(kind: "deploy", tenant: "blog", name: "blog", public_key:, fingerprint: console_key)
    expect(refusal).to eq("That key is blog's deploy key already. Each app needs one of its own")
    described_class.update_all(kind: "personal", tenant: nil, name: "laptop")
    expect(refusal).to eq("That key is laptop already. Each app needs one of its own")
  end

  it "replaces the one the page showed, until it was on an instance or while a change carries it" do
    make!
    stale = "shop's deploy key is another by now. Reload the page"
    expect([ refusal(public_key(:second)), refusal(public_key(:second), replaces: console_key(:second)) ]).to eq([ stale, stale ])
    change = ChangeRequest.create!(root: "shop", kind: "request", title: "Request web-1", state: "waiting_for_approval", files: [ instance_file("web-1"), *described_class.files_for("shop") ], **ChangeRequest.requested_by(operator))
    expect(refusal(public_key(:second), replaces: console_key)).to eq("Change ##{change.id} has this key. Finish or reject it first")
    change.update_columns(state: "rejected")
    expect(make!(public_key(:second), replaces: console_key).fingerprint).to eq(console_key(:second))
    expect(AuditEvent.where(action: Audit::Actions::DEPLOY_KEY_REPLACED).count).to eq(1)
    described_class.used!([ { "fingerprint" => console_key(:second) } ])
    expect(refusal(public_key, replaces: console_key(:second))).to eq("shop's deploy key is on an instance, so it can't be replaced here yet")
    expect(described_class.deploy_of("shop").fingerprint).to eq(console_key(:second))
    tenant.destroy!
    expect([ described_class.count, new_tenant!("shop", deploy_key_not_needed: false).then { refusal(public_key, replaces: console_key(:second)) } ]).to eq([ 0, stale ])
  end

  it "is said not to be needed once, only without one, and making one takes that back" do
    expect([ described_class.not_needed!(tenant:, actor: operator), described_class.not_needed!(tenant:, actor: operator) ]).to eq([ true, false ])
    expect([ tenant.reload.deploy_key_not_needed, AuditEvent.where(action: Audit::Actions::DEPLOY_KEY_NOT_NEEDED).count ]).to eq([ true, 1 ])
    make!
    expect([ tenant.reload.deploy_key_not_needed, described_class.not_needed!(tenant:, actor: operator) ]).to eq([ false, false ])
  end

  def instance_file(name) = { "write" => { "name" => name, "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" } }

  describe "in a change" do
    def change(kind = "request", *files, **) = ChangeRequest.new(root: "shop", kind:, title: "x", state: "proposing", files: [ instance_file("web-1"), *files ], **ChangeRequest.requested_by(operator), **)

    it "is one more file of a request or a rebuild, its own tenant's, once, and of nothing else" do
      key = make!.then { described_class.files_for("shop").sole }
      made = change("request", key)
      expect(made).to be_valid
      expect([ made.paths, made.recorded_paths ]).to all(eq(%w[tf-config/tenants/shop/instance_web-1.tf tf-config/generated/ssh_keys/shop.tfvars]))
      rebuild = change("rebuild", key, id: 7).tap { _1.files.first["write"]["rebuild"] = "7" }
      expect(rebuild).to be_valid
      other = { "deploy_key" => key["deploy_key"].merge("tenant" => "blog") }
      [ change("resize", key), change("request", key, key), change("request", other), change("request", key.merge("tenant" => "shop")) ].each { expect(_1).not_to be_valid }
      expect(change("resize", key).tap(&:valid?).errors[:files]).to eq([ "can only add its own tenant's deploy key, once, to an instance it makes" ])
      described_class.update_all(main_at: Time.current)
      expect(described_class.files_for("shop")).to eq([])
    end
  end
end
