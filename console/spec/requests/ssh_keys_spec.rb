require "rails_helper"

# Settings → SSH keys (SSH-KEYS; mockup keys-settings.html).
RSpec.describe "SSH keys", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def rows = page.css(".tn.c-key").map { |row| [ row.at_css("strong").text, row.at_css(".stt").text.squish ] }

  def unread = page.css("#keys_unread li").map { _1.text.squish }

  def key!(name, fingerprint, kind: "personal", **) = SshKey.create!(kind:, name:, fingerprint:, public_key:, **)

  def instance!(name, *fingerprints, tenant: "shop", read_at: Time.current, **)
    keys = fingerprints.map { { "name" => "old-desktop", "fingerprint" => _1, "kind" => "personal" } } if fingerprints.any?
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", ssh_keys: keys, ssh_keys_read_at: (read_at if keys), **)
  end

  let(:laptop) { "SHA256:#{'L' * 43}" }
  let(:deploy) { "SHA256:#{'D' * 43}" }
  let(:other) { "SHA256:#{'H' * 43}" }

  before do
    travel_to Time.utc(2026, 12, 28, 9, 30)
    new_tenant!("shop")
    new_tenant!("payments")
  end

  it "says of each key whether it is on every instance it belongs on, and lists those added by hand" do
    vm_access!
    key!("laptop", laptop)
    key!("shop", deploy, kind: "deploy", tenant: "shop", main_at: Time.current)
    web = instance!("web-1", laptop, console_key, deploy)
    instance!("db-1", laptop, console_key, deploy, other, read_at: Time.utc(2026, 12, 28, 5, 35))
    instance!("gone-1", removed_at: Time.current)
    get ssh_keys_path
    expect(page.at_css("nav[aria-label=Settings] a[aria-current=page]").text.squish).to eq("SSH keys")
    expect(rows).to eq([ [ "laptop", "On all 2" ], [ "Console", "On all 2" ], [ "shop", "On all 2" ] ])
    expect(page.css(".c-key a.hit").map { _1["href"] }).to eq([ tenant_path("shop", tab: "settings", anchor: "deploy_key") ])
    expect(page.at_css("#keys_by_hand").text.squish).to eq("1 key added by hand db-1 old-desktop SHA256:HHHHHHHH… The console leaves it alone. A rebuild doesn't put it back.")
    expect(page.at_css("#keys_read").text.squish).to eq("Read 28 Dec 05:35 UTC Read again")
    get instance_path(web, tab: "settings")
    expect(page.at_css("#instance_details a[href='#{ssh_keys_path}']").text).to eq("3")
    get instance_path(Instance.find_by!(name: "db-1"), tab: "settings")
    expect(page.at_css("#instance_details a[href='#{ssh_keys_path}']").text).to eq("3, and 1 added by hand")
  end

  it "names the instances without a key, those nobody knows of and why, and one that kept its old tenant's" do
    vm_access!
    key!("laptop", laptop)
    key!("shop", deploy, kind: "deploy", tenant: "shop", main_at: Time.current)
    key!("payments", "SHA256:#{'P' * 43}", kind: "deploy", tenant: "payments", main_at: Time.current)
    instance!("web-1", console_key, deploy)
    instance!("db-1", ssh_keys_unread: "It's off")
    get ssh_keys_path
    expect(rows).to eq([ [ "laptop", "Not on web-1 On 0 of 2" ], [ "Console", "On 1 of 2 Not known for db-1" ], [ "payments", "No instances" ], [ "shop", "On 1 of 2 Not known for db-1" ] ])
    expect(unread).to eq([ "Not known for db-1 It's off. Never read" ])
    Instance.find_by!(name: "web-1").update!(tenant: "payments")
    Instance.find_by!(name: "db-1").update!(ssh_keys: [ { "fingerprint" => deploy } ], ssh_keys_read_at: nil, ssh_keys_unread: nil)
    get ssh_keys_path
    expect(rows.last(2)).to eq([ [ "payments", "Not on web-1 On 0 of 1" ], [ "shop", "Also on web-1 Not shop's" ] ])
    get instance_path(Instance.find_by!(name: "web-1"), tab: "settings")
    expect(page.at_css("#instance_details a[href='#{ssh_keys_path}']").text).to eq("1, and 1 more")
    expect(page.at_css("#keys_by_hand")).to be_nil # it is shop's, and nobody added it
    3.times { instance!("app-#{_1}", laptop) }
    instance!("app-3", laptop)
    get ssh_keys_path
    expect(rows.second).to eq([ "Console", "Not on 5 instances On 1 of 6" ])
    Instance.where.not(name: "app-3").destroy_all
    get ssh_keys_path
    expect(rows.first).to eq([ "laptop", "On app-3" ])
  end

  it "never counts a reading that failed since, or an old one, and says why and when it last read" do
    vm_access!
    key!("laptop", laptop)
    key!("shop", deploy, kind: "deploy", tenant: "shop", main_at: Time.current, used_at: Time.current)
    web = instance!("web-1", laptop, console_key, deploy)
    db = instance!("db-1", laptop, console_key, deploy, read_at: Time.utc(2026, 11, 18, 5, 35))
    get ssh_keys_path
    expect(rows).to all(satisfy { _1.last == "On 1 of 2 Not known for db-1" })
    expect(unread).to eq([ "Not known for db-1 Not read lately. Last read 18 Nov 05:35 UTC" ])
    expect(page.at_css("#keys_read").text.squish).to eq("Read 28 Dec 09:30 UTC Read again")
    db.update!(ssh_keys_read_at: Time.utc(2026, 12, 28, 5, 35), ssh_keys_unread: "Can't reach db-1")
    get ssh_keys_path
    expect(rows.first).to eq([ "laptop", "On 1 of 2 Not known for db-1" ])
    expect(unread).to eq([ "Not known for db-1 Can't reach db-1. Last read 28 Dec 05:35 UTC" ])
    get instance_path(db, tab: "settings")
    expect(page.at_css("#instance_details dd:has(a[href='#{ssh_keys_path}'])").text.squish).to eq("3 Last read 28 Dec 05:35 UTC")
    get tenant_path("shop", tab: "settings")
    expect(page.at_css("#deploy_key").parent.parent.text.squish).to include("On web-1 Not known for db-1 Can't reach db-1. Last read 28 Dec 05:35 UTC")
    db.update!(ssh_keys_unread: nil, power_state: "off", ssh_keys_read_at: Time.utc(2026, 11, 18, 5, 35))
    get ssh_keys_path
    expect(unread).to eq([ "Not known for db-1 It's off. Last read 18 Nov 05:35 UTC" ])
    web.destroy!
    instance!("new-1")
    get ssh_keys_path
    expect(unread.last).to eq("Not known for new-1 Not read yet")
  end

  it "names an instance that still has a removed key, tries again, and says of one that is back that it was removed" do
    vm_access!
    web = instance!("web-1", console_key, deploy, other)
    old = instance!("old-1", console_key, power_state: "off")
    [ [ web, "Can't reach web-1" ], [ old, "It's off" ] ].each { |instance, note| SshKeyRemoval.create!(instance:, fingerprint: deploy, key_name: "shop-deploy-key", asked_by_label: "x", note:) }
    web.update!(ssh_keys: web.ssh_keys.map { _1["fingerprint"] == other ? _1.merge("removed" => true) : _1 })
    get ssh_keys_path
    expect(page.css("#keys_left li").map { _1.text.squish }).to eq([ "shop-deploy-key is still on web-1 Can't reach web-1", "shop-deploy-key is still on old-1 It's off. The key goes once it's back" ])
    expect(page.at_css("#keys_by_hand").text.squish).to start_with("1 key added by hand web-1 old-desktop SHA256:HHHHHHHH…, removed before")
    post take_ssh_keys_off_again_path
    expect(Run.where(job_type: "ssh_keys_remove").sole.started_by_id).to eq(operator.id)
    web.update!(power_state: "off")
    get ssh_keys_path
    expect(page.at_css("#keys_left form")).to be_nil
  end

  describe "Add key" do
    let(:added) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "n" * 32 ].pack("Na*Na*") ].pack('m0')}" }

    def add(name: "laptop-2", public_key: added) = post(ssh_keys_path, params: { name:, public_key: })

    before do
      vm_access!
      key!("laptop", laptop)
      Tenant.find_by!(key: "shop").update!(root_written: true)
    end

    it "opens a change to approve, which the page shows until it is done" do
      get ssh_keys_path(dialog: "add")
      expect(page.at_css("#add_key_dialog").text.squish).to eq("Add key Name Public key Needs approval Cancel Add")
      add
      change = ChangeRequest.sole
      expect(change).to have_attributes(kind: "ssh_key", root: "network", instance_name: "", paths: [ "tf-config/generated/ssh_keys.tfvars" ])
      expect(response).to redirect_to(change_request_path(change))
      follow_redirect!
      expect(page.at_css("h1").text).to include("SSH key laptop-2")
      get ssh_keys_path
      expect([ rows.last, page.at_css("#add_key") ]).to eq([ [ "laptop-2", "Being added" ], nil ])
      change.update_columns(state: "waiting_for_approval")
      get ssh_keys_path
      expect(rows.last).to eq([ "laptop-2", "Waits for your approval" ])
      add(name: "third", public_key: public_key(:second))
      expect(page.at_css("#ssh_key_error").text).to eq("Change ##{change.id} adds a key already. Finish or reject it first")
      get activity_path(type: "access")
      expect(page.text).to include("laptop-2")
    end

    it "says why a key isn't taken, and never draws what was typed" do
      secret = VmAccessSupport.pair(:second).first
      { { public_key: secret } => SshKey::ITS_PRIVATE_HALF, { public_key: "nonsense" } => SshKey::NOT_A_KEY, { public_key: public_key } => "That key is laptop already", { name: "a\"b" } => "Give it a name of letters, digits, spaces and . _ @ -",
        { name: "Laptop" } => "Laptop is another key's name. Give it one of its own" }.each do |typed, why|
        SshKey.personal.first.update_columns(fingerprint: typed[:public_key] == public_key ? console_key : laptop)
        add(**typed)
        expect([ response.status, page.at_css("#ssh_key_error").text ]).to eq([ 422, why ])
        expect(page.at_css("#ssh_key_public_key").text.strip).to eq("")
      end
      Tenant.update_all(root_written: false)
      add
      expect(page.at_css("#ssh_key_error").text).to eq("There is no tenant yet")
      allow(ChangeRequest).to receive(:propose!).and_raise(ChangeRequest::Held, "The network project is held by move #7 (web-1): resume or finish it first.")
      Tenant.update_all(root_written: true)
      add
      expect(page.at_css("#ssh_key_error").text).to include("held by move #7")
      expect(ChangeRequest.count).to eq(0)
    end

    it "says where one is still being added, why it isn't on one, and tries again" do
      row = SshKey.personal.sole.tap { _1.update!(everywhere_at: Time.current) }
      web = instance!("web-1", console_key, ssh_keys_note: "Can't reach web-1")
      get ssh_keys_path
      expect(rows.first).to eq([ "laptop", "Not on web-1 Can't reach web-1" ])
      post try_ssh_key_again_path(row)
      get ssh_keys_path
      expect(rows.first).to eq([ "laptop", "Being added to web-1 On 0 of 1" ])
      Run.delete_all
      web.update!(power_state: "off")
      get ssh_keys_path
      expect(page.at_css(".c-key form")).to be_nil
      post try_ssh_key_again_path("999")
      expect(response).to have_http_status(:not_found)
    end

    it "asks about one that main lists and nobody added here, and keeps it for a code" do
      secret = enrol_second_factor(operator).first
      row = SshKey.personal.sole.tap { _1.update!(stranger: true) }
      instance!("web-1", laptop, console_key)
      get ssh_keys_path
      expect(rows.first.last).to eq("Nobody added it here No key goes on an instance until you keep it")
      post keep_ssh_key_path(row)
      expect(response).to have_http_status(:forbidden)
      expect(page.text.squish).to include("keep the SSH key laptop")
      post keep_ssh_key_path(row), params: { second_factor_code: totp_code(secret) }
      expect(row.reload).to have_attributes(stranger: false, made_by_label: operator.email)
      expect(AuditEvent.where(action: Audit::Actions::SSH_KEY_KNOWN).sole.target_label).to eq("SSH key laptop")
      get ssh_keys_path
      expect(rows.first).to eq([ "laptop", "On web-1" ])
    end
  end

  it "says which keys options limit" do
    vm_access!
    key!("laptop", laptop)
    web = instance!("web-1", laptop, console_key, other)
    web.update!(ssh_keys: web.ssh_keys.map { _1["fingerprint"] == console_key ? _1 : _1.merge("limited" => true) })
    instance!("db-1", laptop, console_key)
    get ssh_keys_path
    expect(rows).to eq([ [ "laptop", "On all 2 Limited on web-1" ], [ "Console", "On all 2" ] ])
    expect(page.at_css("#keys_by_hand dd").text.squish).to eq("old-desktop SHA256:HHHHHHHH…, limited")
    instance!("app-1", ssh_keys_unread: "Can't reach app-1")
    get ssh_keys_path
    expect(rows.first).to eq([ "laptop", "On 2 of 3 Not known for app-1. Limited on web-1" ])
    instance!("app-2", console_key)
    get ssh_keys_path
    expect(rows.first).to eq([ "laptop", "Not on app-2 On 2 of 4. Limited on web-1" ])
  end

  it "reads them when asked, says so meanwhile, and asks for Instance access first" do
    get ssh_keys_path
    expect([ page.at_css(".blank").text, page.at_css("#keys_read") ]).to eq([ "None known yet", nil ])
    instance!("web-1")
    get ssh_keys_path
    expect(page.at_css("#keys_read").text.squish).to eq("Not read on the instances yet Read now")
    post read_ssh_keys_path
    follow_redirect!
    expect(page.text).to include("Set up Instance access in Settings, Integrations first.")
    vm_access!
    post read_ssh_keys_path
    follow_redirect!
    expect(Run.where(job_type: "ssh_keys_read").sole).to have_attributes(root: "shop", started_by_id: operator.id)
    expect(page.at_css("#keys_read").text.squish).to eq("Reading the instances")
  end
end
