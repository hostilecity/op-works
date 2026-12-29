require "rails_helper"

# Settings → SSH keys (SSH-KEYS; mockup keys-settings.html).
RSpec.describe "SSH keys", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def rows = page.css(".tn.c-key").map { |row| [ row.at_css("strong").text, row.at_css(".stt").text.squish ] }

  def unread = page.css("#keys_unread li").map { _1.text.squish }

  def key!(name, fingerprint, kind: "personal", **) = SshKey.create!(kind:, name:, fingerprint:, public_key:, **)

  def own(fingerprint = deploy) = { "public_key" => public_key, "fingerprint" => fingerprint, "by" => "jane@example.com", "at" => "2026-12-28T09:00:00Z" }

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
    web = instance!("web-1", laptop, console_key, deploy, deploy_key: own)
    instance!("db-1", laptop, console_key, other, read_at: Time.utc(2026, 12, 28, 5, 35))
    instance!("gone-1", removed_at: Time.current)
    get ssh_keys_path
    expect(page.at_css("nav[aria-label=Settings] a[aria-current=page]").text.squish).to eq("SSH keys")
    expect(rows).to eq([ [ "laptop", "On all 2" ], [ "Console", "On all 2" ], [ "web-1", "On web-1" ] ])
    expect(page.css(".c-key small").last.text).to eq("Tenant shop · SHA256:DDDDDDDD…")
    expect(page.css(".c-key a.hit").map { _1["href"] }).to eq([ instance_path(web, tab: "settings", anchor: "deploy_key_heading") ])
    expect(page.at_css("#keys_by_hand").text.squish).to eq("1 key added by hand db-1 old-desktop SHA256:HHHHHHHH… The console leaves it alone. A rebuild doesn't put it back.")
    expect(page.at_css("#keys_read").text.squish).to eq("Read 28 Dec 05:35 UTC Read again")
    get instance_path(web, tab: "settings")
    expect(page.at_css("#instance_details a[href='#{ssh_keys_path}']").text).to eq("3")
    get instance_path(Instance.find_by!(name: "db-1"), tab: "settings")
    expect(page.at_css("#instance_details a[href='#{ssh_keys_path}']").text).to eq("2, and 1 added by hand")
  end

  it "names the instances without a key, and those nobody knows of and why" do
    vm_access!
    key!("laptop", laptop)
    instance!("web-1", console_key)
    instance!("db-1", ssh_keys_unread: "It's off")
    get ssh_keys_path
    expect(rows).to eq([ [ "laptop", "Not on web-1 On 0 of 2" ], [ "Console", "On 1 of 2 Not known for db-1" ] ])
    expect(unread).to eq([ "Not known for db-1 It's off. Never read" ])
    3.times { instance!("app-#{_1}", laptop) }
    instance!("app-3", laptop)
    get ssh_keys_path
    expect(rows.second).to eq([ "Console", "Not on 4 instances On 1 of 6" ])
    Instance.where.not(name: "app-3").destroy_all
    get ssh_keys_path
    expect(rows.first).to eq([ "laptop", "On app-3" ])
  end

  it "says of each instance's own deploy key whether it is there, and of no other instance's" do
    vm_access!
    web = instance!("web-1", console_key, deploy_key: own, ssh_keys_note: "Can't reach web-1")
    instance!("api-1", console_key, power_state: "off", deploy_key: own)
    instance!("app-1", console_key, deploy, deploy_key: own, read_at: Time.utc(2026, 11, 18, 5, 35))
    instance!("app-2", console_key, deploy_key: own.merge("stranger" => true))
    limited = instance!("app-3", deploy, deploy_key: own)
    limited.update!(ssh_keys: [ limited.ssh_keys.first.merge("limited" => true) ])
    get ssh_keys_path
    expect(rows.drop(1)).to eq([ [ "api-1", "Not on api-1 yet It's off. It goes on once it's back" ], [ "app-1", "Not known for app-1 Not read lately" ], [ "app-2", "Nobody made it here It goes on no instance until you keep it" ],
                                 [ "app-3", "On app-3 Limited" ], [ "web-1", "Not on web-1 Can't reach web-1" ] ])
    run = Runs.put_owed_keys!("shop")
    get ssh_keys_path
    expect([ rows.last, page.at_css(".c-key a[href='#{run_path(run)}']").present? ]).to eq([ [ "web-1", "Being added to web-1" ], true ])
    web.update!(ssh_keys: [ { "fingerprint" => "SHA256:old" } ], old_deploy_keys: [ "SHA256:old" ]) # which is no key added by hand
    get ssh_keys_path
    expect(rows.last).to eq([ "web-1", "Being replaced on web-1" ])
    web.update!(ssh_keys: [ { "fingerprint" => deploy } ])
    get ssh_keys_path
    expect(rows.last).to eq([ "web-1", "On web-1" ])
    expect(page.at_css("#keys_by_hand")).to be_nil
  end

  it "never counts a reading that failed since, or an old one, and says why and when it last read" do
    vm_access!
    key!("laptop", laptop)
    web = instance!("web-1", laptop, console_key)
    db = instance!("db-1", laptop, console_key, read_at: Time.utc(2026, 11, 18, 5, 35))
    get ssh_keys_path
    expect(rows).to all(satisfy { _1.last == "On 1 of 2 Not known for db-1" })
    expect(unread).to eq([ "Not known for db-1 Not read lately. Last read 18 Nov 05:35 UTC" ])
    expect(page.at_css("#keys_read").text.squish).to eq("Read 28 Dec 09:30 UTC Read again")
    db.update!(ssh_keys_read_at: Time.utc(2026, 12, 28, 5, 35), ssh_keys_unread: "Can't reach db-1")
    get ssh_keys_path
    expect(rows.first).to eq([ "laptop", "On 1 of 2 Not known for db-1" ])
    expect(unread).to eq([ "Not known for db-1 Can't reach db-1. Last read 28 Dec 05:35 UTC" ])
    get instance_path(db, tab: "settings")
    expect(page.at_css("#instance_details dd:has(a[href='#{ssh_keys_path}'])").text.squish).to eq("2 Last read 28 Dec 05:35 UTC")
    db.update!(ssh_keys_unread: nil, power_state: "off", ssh_keys_read_at: Time.utc(2026, 11, 18, 5, 35))
    get ssh_keys_path
    expect(unread).to eq([ "Not known for db-1 It's off. Last read 18 Nov 05:35 UTC" ])
    web.destroy!
    instance!("new-1")
    get ssh_keys_path
    expect(unread.last).to eq("Not known for new-1 Not read yet")
  end

  describe "Add key" do
    let(:added) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "n" * 32 ].pack("Na*Na*") ].pack('m0')}" }

    def add(name: "laptop-2", public_key: added) = post(ssh_keys_path, params: { name:, public_key: })

    before do
      vm_access!
      SshKey.transaction { [ SshKey.addable!, SshKey.taken!([]) ] }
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
      expect(page.at_css("#ssh_key_public_key_error").text.squish).to eq("Change ##{change.id} changes these keys already. Finish or reject it first")
      get activity_path(type: "access")
      expect(page.text).to include("laptop-2")
    end

    it "isn't offered while main has the list in two files" do
      allow(SshKey).to receive(:addable?).and_return(false)
      get ssh_keys_path(dialog: "add")
      expect([ page.at_css("#add_key"), page.at_css("#add_key_dialog") ]).to eq([ nil, nil ])
      add
      expect(response).to redirect_to(ssh_keys_path)
      expect([ flash[:alert], ChangeRequest.count ]).to eq([ "No key can be added yet.", 0 ])
      expect { SshKey.add!(name: "laptop-2", public_key: added, actor: operator) }.to raise_error(SshKey::Refused, "No key can be added yet")
    end

    it "says of the console's earlier key only to take it off main, and never keeps or adds it" do
      secret = enrol_second_factor(operator).first
      instance!("web-1", laptop, console_key)
      row = SshKey.personal.sole.tap { _1.update!(stranger: true) }
      SshKey.transaction { SshKey.console_seen!(laptop) }
      get ssh_keys_path
      expect(rows.first).to eq([ "laptop", "The console's earlier key Take it off main" ])
      expect(page.css(".c-key form")).to be_empty
      post keep_ssh_key_path(row), params: { second_factor_code: totp_code(secret) }
      expect(row.reload).to have_attributes(stranger: true, everywhere_at: nil)
      SshKey.transaction { SshKey.console_seen!(Integrations::InstanceAccess.fingerprint(added)) }
      add
      expect(page.at_css("#ssh_key_public_key_error").text.squish).to eq("That was the console's own key. Use another")
      Instance.current.find_by!(name: "web-1").update!(deploy_key: { "public_key" => public_key(:second), "fingerprint" => console_key(:second) })
      add(public_key: public_key(:second))
      expect(page.at_css("#ssh_key_public_key_error").text.squish).to eq("That key is web-1's deploy key already")
    end

    it "says why a key isn't taken, and never draws what was typed" do
      secret = VmAccessSupport.pair(:second).first
      { { public_key: secret } => SshKey::ITS_PRIVATE_HALF, { public_key: "nonsense" } => SshKey::NOT_A_KEY, { public_key: public_key } => "That key is laptop already", { public_key: "PuTTY-User-Key-File-3: ssh-ed25519\nEncryption: none" } => SshKey::ITS_PRIVATE_HALF, { name: "Homelab-Console-Worker" } => "That name is the console's own. Give it another",
        { name: "console" } => "That name is the console's own. Give it another", { name: "a\"b" } => "Give it a name of letters, digits, spaces and . _ @ -",
        { name: "Laptop" } => "Laptop is another key's name. Give it one of its own" }.each do |typed, why|
        SshKey.personal.first.update_columns(fingerprint: typed[:public_key] == public_key ? console_key : laptop)
        add(**typed)
        expect([ response.status, page.at_css("#ssh_key_public_key_error").text.squish ]).to eq([ 422, why ])
        expect(page.at_css("#ssh_key_public_key").text.strip).to eq("")
      end
      Tenant.update_all(root_written: false)
      add
      expect(page.at_css("#ssh_key_public_key_error").text.squish).to eq("There is no tenant yet")
      allow(ChangeRequest).to receive(:propose!).and_raise(ChangeRequest::Held, "The network project is held by move #7 (web-1): resume or finish it first.")
      Tenant.update_all(root_written: true)
      add
      expect(page.at_css("#ssh_key_public_key_error").text.squish).to include("held by move #7")
      expect(ChangeRequest.count).to eq(0)
    end

    it "removes one with a new code each time, never the last, and says how it goes" do
      secret = enrol_second_factor(operator).first
      code = -> { totp_code(secret).tap { travel 31.seconds } }
      row = SshKey.personal.sole.tap { _1.update!(everywhere_at: Time.current) }
      web = instance!("web-1", laptop, console_key)
      db = instance!("db-1", laptop, other, console_key, power_state: "off")
      get ssh_keys_path
      expect(page.css(".c-key .bs.bad")).to be_empty
      get ssh_keys_path(remove: row.id)
      expect(page.at_css("#remove_key_dialog")).to be_nil
      expect { row.remove!(actor: operator, seen: row.removal_as) }.to raise_error(SshKey::Refused, "laptop is the last of your keys. Add another first")
      key!("laptop-2", other)
      get ssh_keys_path
      expect(page.css(".c-key .bs.bad").map { _1["aria-label"] }).to eq([ "Remove laptop", "Remove laptop-2" ])
      get ssh_keys_path(remove: row.id)
      dialog = page.at_css("#remove_key_dialog")
      expect(dialog.text.squish).to eq("Remove laptop? It can't sign in to any instance after that. Sessions that are open stay open. db-1 is off: it comes off once it's back. None of your other keys is known to be on web-1. Cancel Remove")
      seen = dialog.at_css("input[name=seen]")["value"]
      post remove_ssh_key_path(row), params: { seen: }
      expect([ response.status, ChangeRequest.count ]).to eq([ 403, 0 ])
      expect(page.text.squish).to include("remove the SSH key laptop")
      post remove_ssh_key_path(row), params: { seen: "another", second_factor_code: code.() }
      expect(flash[:alert]).to eq("The key or the instances are others by now. Check them again")
      post remove_ssh_key_path(row), params: { seen:, second_factor_code: code.() }
      change = ChangeRequest.sole
      expect(row.reload.removing).to include("change" => change.id, "by" => operator.id)
      expect([ Run.where(job_type: "ssh_keys").count, SshKey.losing("shop") ]).to eq([ 0, [] ]) # main's list is looked at first
      SshKey.leave!(change)
      expect(Run.where(job_type: "ssh_keys").pluck(:root)).to eq(%w[shop]) # the instances don't wait for the change
      get ssh_keys_path
      expect([ rows.first, page.css(".c-key .bs.bad").size, page.at_css("#add_key") ]).to eq([ [ "laptop", "Being removed" ], 0, nil ])
      get change_request_path(change)
      expect(page.at_css("h1").text).to include("Remove SSH key laptop")
      change.update_columns(state: "waiting_for_approval")
      get ssh_keys_path
      expect(rows.first).to eq([ "laptop", "Its removal waits for your approval" ])
      expect { row.remove!(actor: operator, seen: row.removal_as) }.to raise_error(SshKey::Refused, "laptop is being removed already")
      expect { SshKey.personal.last.remove!(actor: operator, seen: "") }.to raise_error(SshKey::Refused, "laptop-2 is the last of your keys. Add another first")

      # Rejected: it stays on main, and goes back where it came off only with a code.
      web.update!(ssh_keys: [ { "fingerprint" => console_key } ])
      expect(change.reload.reject!(actor: operator)).to be(true)
      expect(row.reload).to have_attributes(removing: nil, everywhere_at: nil, off_since: be_present)
      expect([ SshKey.given.pluck(:name), row.others.map(&:name) ]).to eq([ %w[laptop-2], %w[laptop-2] ])
      expect(SshKey.personal.last.others).to eq([])
      Run.delete_all
      get ssh_keys_path
      expect(rows.first).to eq([ "laptop", "Its removal didn't go through On 1 of 2. No instance gets it until you put it back" ])
      expect(page.css(".c-key .act").first.text.squish).to eq("Put it back Rotate Remove")
      post keep_ssh_key_path(row), params: { second_factor_code: code.() }
      expect([ row.reload.everywhere_at.present?, row.off_since, Run.where(job_type: "ssh_keys").count ]).to eq([ true, nil, 1 ])
      expect(db.reload.opened_by?(laptop)).to be(true)
    end

    it "rotates one: the new key takes the old one's place at once, and an instance that is off swaps when it is back" do
      row = SshKey.personal.sole
      web = instance!("web-1", laptop, console_key)
      db = instance!("db-1", laptop, console_key, power_state: "off")
      get ssh_keys_path
      expect(page.css(".c-key .bs").map { _1["aria-label"] }).to eq([ "Rotate laptop" ])
      get ssh_keys_path(rotate: row.id)
      expect(page.at_css("#rotate_key_dialog").text.squish).to eq("Rotate laptop New public key The old key stops working once you approve. Make sure you can sign in with the new one. Needs approval Cancel Rotate")
      expect(page.at_css("#new_public_key_error").key?("hidden")).to be(true)
      typed = VmAccessSupport.pair(:second).first
      post rotate_ssh_key_path(row), params: { public_key: typed }
      expect([ response.status, page.at_css("#new_public_key_error").text.squish, page.at_css("#new_public_key")["aria-invalid"], page.at_css("#new_public_key_error svg").present? ]).to eq([ 422, SshKey::ITS_PRIVATE_HALF, "true", true ])
      expect(page.text).not_to include(typed.lines[1].strip)
      post rotate_ssh_key_path(row), params: { public_key: "#{added} jane@home" }
      change = ChangeRequest.sole
      expect(response).to redirect_to(change_request_path(change))
      expect(change.files.first["personal_keys"]["add"]).to eq("name" => "laptop", "public_key" => added, "rotates" => laptop)
      follow_redirect!
      expect(page.at_css("h1").text).to include("Rotate SSH key laptop")
      get ssh_keys_path
      expect([ rows.first, rows.size, page.css(".c-key .bs") ]).to match([ [ "laptop", "Its new key is being added" ], 2, be_empty ])
      change.update_columns(state: "waiting_for_approval")
      get ssh_keys_path
      expect(rows.first).to eq([ "laptop", "Its new key waits for your approval" ])

      change.update_columns(state: "applied")
      fresh = SshKey.added_by(change)
      expect([ SshKey.personal.to_a, RemovedSshKey.pluck(:name, :fingerprint), SshKey.losing("shop").map(&:name) ]).to eq([ [ fresh ], [ [ "laptop", laptop ] ], %w[db-1 web-1] ])
      get ssh_keys_path
      expect(rows).to eq([ [ "laptop", "New key isn't on db-1 and web-1 yet The old key still works" ], [ "Console", "On all 2" ] ])
      expect(page.css(".c-key small").first.text.squish).to eq("New: #{fresh.fingerprint.first(15)}…Old: #{laptop.first(15)}…")
      expect([ page.css(".c-key .act").first.text.squish, page.at_css("#keys_by_hand") ]).to eq([ "Try again Rotate", nil ])
      post try_ssh_key_again_path(fresh)
      expect(Run.where(job_type: "ssh_keys").count).to eq(1)
      get ssh_keys_path
      expect(rows.first).to eq([ "laptop", "Being replaced on web-1" ])
      Run.delete_all
      web.update!(ssh_keys: [ console_key, fresh.fingerprint ].map { { "fingerprint" => _1 } })
      get ssh_keys_path
      expect(rows.first).to eq([ "laptop", "New key goes on when db-1 is back" ])
      db.update!(power_state: "on", ssh_keys_note: "Can't reach db-1")
      get ssh_keys_path
      expect(rows.first).to eq([ "laptop", "New key isn't on db-1 yet Can't reach db-1. The old key still works" ])

      # The new one was wrong: rotated again, back to the first, before the swap was done everywhere.
      again = ChangeRequest.find(SshKey.add!(rotates: fresh, public_key: public_key(:third), actor: operator).id)
      again.update_columns(state: "applied")
      last = SshKey.added_by(again)
      expect([ SshKey.personal.to_a, RemovedSshKey.count ]).to eq([ [ last ], 2 ])
      back = ChangeRequest.find(SshKey.add!(rotates: last, public_key: added, actor: operator).id)
      back.update_columns(state: "applied")
      SshKey.added_by(back)
      get ssh_keys_path
      expect([ SshKey.personal.pluck(:public_key), RemovedSshKey.pluck(:fingerprint), rows.size ]).to match([ [ added ], contain_exactly(laptop, console_key(:third)), 2 ])
      expect { SshKey.add!(name: "spare", public_key: public_key(:third), actor: operator) }.to change(ChangeRequest, :count).by(1)
      row = SshKey.personal.sole
      post rotate_ssh_key_path(row), params: { public_key: public_key(:second) }
      expect(flash[:alert]).to eq("Change ##{ChangeRequest.maximum(:id)} changes these keys already. Finish or reject it first")
      ChangeRequest.last.update_columns(state: "rejected")
      row.update!(stranger: true)
      post rotate_ssh_key_path(row), params: { public_key: public_key(:second) }
      expect(page.at_css("#new_public_key_error").text.squish).to eq("laptop can't be rotated now. Reload the page")
    end

    it "says of one that was removed where it still is, and tries again" do
      SshKey.personal.delete_all
      RemovedSshKey.create!(name: "laptop", fingerprint: laptop, removed_on: "2026-12-28")
      get ssh_keys_path
      expect(rows.map(&:first)).to eq(%w[Console]) # no instance has it
      web = instance!("web-1", laptop, console_key, ssh_keys_note: "Can't reach web-1")
      get ssh_keys_path
      expect(rows.last).to eq([ "laptop", "Not off web-1 yet Can't reach web-1. It still works" ])
      expect(page.at_css("#keys_by_hand")).to be_nil
      post take_ssh_keys_off_again_path
      get ssh_keys_path
      expect(rows.last).to eq([ "laptop", "Being removed from web-1" ])
      web.update!(power_state: "off")
      get ssh_keys_path
      expect(rows.last).to eq([ "laptop", "Comes off when web-1 is back" ])
    end

    it "leaves an instance the key as its own deploy key, though it was taken off every instance" do
      RemovedSshKey.create!(name: "old", fingerprint: deploy, removed_on: "2026-12-28")
      web = instance!("web-1", laptop, console_key, deploy, deploy_key: own)
      get ssh_keys_path
      expect([ SshKey.owed("shop"), rows.map(&:first) ]).to eq([ [], %w[laptop Console web-1] ])
      web.update!(deploy_key: own.merge("stranger" => true))
      expect(SshKey.losing("shop")).to eq([ web ]) # nobody approved that one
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

    it "approves no new instance while main lists one that nobody added here, and says why" do
      SshKey.personal.sole.update!(stranger: true)
      write = { "name" => "web-1", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" }
      change = ChangeRequest.propose!(root: "shop", title: "Request web-1", files: [ { "write" => write } ], actor: operator)
      change.update_columns(state: "waiting_for_approval", plan_hash: "f" * 64, head_sha: "b" * 40, base_sha: "a" * 40, pr_number: 42)
      post approve_change_request_path(change), params: { plan_hash: "f" * 64 }
      expect(flash[:alert]).to eq("Nothing was approved: Main lists the SSH key laptop, which nobody added here, and a new instance would get it. Look at it in Settings, SSH keys.")
      expect(change.reload.state).to eq("waiting_for_approval")
    end

    it "asks about one that main lists and nobody added here, and keeps it for a code" do
      secret = enrol_second_factor(operator).first
      row = SshKey.personal.sole.tap { _1.update!(stranger: true) }
      instance!("web-1", laptop, console_key)
      instance!("web-2", console_key, power_state: "on")
      get ssh_keys_path
      expect(rows.first.last).to eq("Nobody added it here Until you keep it, no instance is made and no key goes on one")
      post keep_ssh_key_path(row)
      expect(response).to have_http_status(:forbidden)
      expect(page.text.squish).to include("keep the SSH key laptop")
      post keep_ssh_key_path(row), params: { second_factor_code: totp_code(secret) }
      expect(row.reload).to have_attributes(stranger: false, made_by_label: operator.email)
      expect(AuditEvent.where(action: Audit::Actions::SSH_KEY_KNOWN).sole.target_label).to eq("SSH key laptop")
      get ssh_keys_path
      expect(rows.first).to eq([ "laptop", "Being added to web-2 On 1 of 2" ])
      expect(row.everywhere_at).to be_present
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

  describe "the console's own key" do
    let(:old) { console_key }
    let(:new) { console_key(:second) }
    let(:secret) { enrol_second_factor(operator).first }
    let(:code) { { second_factor_code: totp_code(secret) } }

    def console_rotation!(state = "putting", **)
      change = ChangeRequest.create!(root: "network", kind: "ssh_key", title: "x", state: "applied", approved_plan_hash: "a" * 64, files: [ { "personal_keys" => { "add" => { "name" => "homelab-console-worker", "console" => true, "rotates" => old }, "roots" => [ "shop" ], "lines" => [ "#{public_key} x" ] } } ], **ChangeRequest.requested_by(operator))
      ConsoleKeyRotation.create!(state:, old_public_key: public_key, old_fingerprint: old, new_public_key: public_key(:second), new_fingerprint: new, approved_by_id: operator.id, change_request_id: change.id, **)
    end

    def console_line = page.css(".tn.c-key").find { _1.at_css("strong").text == "Console" }

    def status = console_line.at_css(".stt").text.squish

    def acts = console_line.css(".act .bs").map { _1.text.squish }

    before do
      vm_access!
      SshKey.addable!
    end

    it "is rotated by a change to approve, once its database is backed up, and says why not until then" do
      new_tenant!("op-works")
      own = instance!("console", old, tenant: "op-works")
      get ssh_keys_path
      expect(page.at_css("#console_key_refused a")["href"]).to eq(instance_path(own, tab: "settings"))
      expect(page.at_css("#console_key_refused").text).to eq("Set up a backup of the console's database first")
      post rotate_console_key_path
      expect([ response, flash[:alert] ]).to match([ redirect_to(ssh_keys_path), "Set up a backup of the console's database first" ])
      allow(ConsoleKeyRotation).to receive(:refusal).and_return("Its key is being rotated")
      get ssh_keys_path
      expect(page.at_css("#console_key_refused").text.squish).to eq("Its key is being rotated")
      allow(ConsoleKeyRotation).to receive(:refusal)
      get ssh_keys_path
      expect(acts).to eq(%w[Rotate])
      post rotate_console_key_path
      expect(response).to redirect_to(change_request_path(ChangeRequest.last))
      get ssh_keys_path
      expect([ status, acts ]).to eq([ "Its new key is being made", [] ])
      ChangeRequest.last.update_columns(state: "waiting_for_approval")
      get ssh_keys_path
      expect(status).to eq("Its new key waits for your approval")
      get edit_integration_path("vm_access")
      expect(page.at_css("#key_rotating a")["href"]).to eq(ssh_keys_path)
      expect(page.css("#integration_secret, #integration_settings_user, input[value='Save and test']")).to be_empty
      expect(page.text).to include("Test the saved settings")
    end

    it "shows where the new key is, what is waited for and what went wrong, with both keys" do
      web, db = instance!("web-1", old, new), instance!("db-1", old, power_state: "off")
      rotation = console_rotation!(confirmed: [ web.id ])
      get ssh_keys_path
      expect(console_line.at_css("small").text).to eq("New: #{new.first(15)}…Old: #{old.first(15)}…")
      expect([ status, acts, page.at_css("#keys_by_hand") ]).to eq([ "New key on 1 of 2 db-1 is off. It goes on when db-1 is back", [ "Finish without it", "Stop" ], nil ])
      db.update!(power_state: "on")
      get ssh_keys_path
      expect(status).to eq("New key on 1 of 2")
      db.update!(ssh_keys_note: "Can't reach db-1")
      get ssh_keys_path
      expect([ status, acts ]).to eq([ "New key on 1 of 2 db-1: Can't reach db-1", [ "Try again", "Finish without it", "Stop" ] ])
      web.update!(ssh_keys_note: "No")
      rotation.update!(confirmed: [])
      get ssh_keys_path
      expect(status).to eq("New key on 1 of 2 It didn't work on db-1 and web-1")
      [ web, db ].each { _1.update!(ssh_keys_note: nil) }
      rotation.update!(note: "It stopped")
      get ssh_keys_path
      expect(status).to eq("New key on 1 of 2 It stopped")
      get root_path
      expect(page.at_css("details.bell").text.squish).to include("Rotating the console's SSH key is stuck It stopped")
      post try_console_key_again_path
      expect([ rotation.reload.note, Run.where(job_type: "ssh_keys").count ]).to eq([ nil, 1 ])
      get ssh_keys_path
      expect(console_line.at_css(".sta a")["href"]).to eq(run_path(Run.find_by!(job_type: "ssh_keys")))
    end

    it "finishes without an instance with a new code, and shows the line to add there" do
      web, db = instance!("web-1", old, new, laptop), instance!("db-1", old, power_state: "off")
      rotation = console_rotation!(confirmed: [ web.id ])
      get ssh_keys_path(dialog: "without")
      dialog = page.at_css("#without_dialog")
      expect(dialog.css("p").map { _1.text.squish }).to eq([ "The old key is taken off the other 1 and deleted.", "The console can't sign in to db-1 after that, until you add the new key there yourself or rebuild it.", "None of your own keys is known to be on db-1." ])
      key!("laptop", laptop)
      db.update!(ssh_keys: db.ssh_keys + [ { "fingerprint" => laptop } ])
      get ssh_keys_path(dialog: "without")
      expect(page.at_css("#without_dialog").text).to include("Your own key still works on db-1.")
      seen = page.at_css("#without_dialog [name=seen]")["value"]
      post finish_console_key_path, params: { seen: }
      expect(rotation.reload.given_up).to eq([])
      post finish_console_key_path, params: { seen: "x", **code }
      expect(flash[:alert]).to include("others by now")
      travel 1.minute
      post finish_console_key_path, params: { seen:, second_factor_code: totp_code(secret) }
      expect(rotation.reload).to have_attributes(given_up: [ db.id ], approved_by_id: operator.id)

      Integration.for("vm_access").update!(check_results: [ { "ok" => true, "text" => "Its public key: #{public_key(:second)}" } ])
      rotation.update!(state: "finished")
      get ssh_keys_path
      expect(page.at_css("#keys_left_out pre").text).to eq("#{public_key(:second)} homelab-console-worker")
      expect(page.at_css("#keys_left_out p").text).to include("The console can't sign in to db-1.", "~engineer/.ssh/authorized_keys", "Or rebuild it.")
      RemovedSshKey.create!(fingerprint: old, name: "Console's old key", removed_on: Date.current)
      SshKey.console_seen!(old)
      web.update!(ssh_keys: web.ssh_keys.reject { _1["fingerprint"] == old })
      get ssh_keys_path
      expect([ rows.map(&:first), page.at_css("#keys_by_hand") ]).to eq([ %w[laptop Console], nil ]) # it opens nothing any more
      get edit_integration_path("vm_access")
      expect(page.css("section").last.text.squish).to include("Its public key", "when the key was rotated")
    end

    it "shows the line to add where a snapshot from before the switch was restored, until the console gets in again" do
      denied = Runs::Reach.words(:sign_in, "web-1").delete_suffix(".")
      web = instance!("web-1", old, new, ssh_keys_note: denied)
      rotation = console_rotation!("putting", confirmed: [ web.id ])
      box = -> { get(ssh_keys_path) && page.at_css("#keys_left_out")&.text&.squish }
      expect(box.call).to be_nil # its old key still works
      Integration.for("vm_access").update!(check_results: [ { "ok" => true, "text" => "Its public key: #{public_key(:second)}" } ])
      %w[switched clearing finished].each do |state|
        rotation.update!(state:)
        expect(box.call).to include("The console can't sign in to web-1. Add its new key to ~engineer/.ssh/authorized_keys", public_key(:second))
      end
      rotation.update!(state: "clearing")
      get ssh_keys_path
      expect(status).to eq("Old key is being removed Can't sign in to web-1")
      rotation.update!(state: "finished")
      web.update!(ssh_keys_note: "Can't reach web-1: check that it's on and that its address is right")
      expect(box.call).to be_nil # nothing to add
      web.update!(ssh_keys_unread: denied)
      expect(box.call).to be_present
      web.update!(ssh_keys_unread: nil, ssh_keys: [ { "fingerprint" => old } ])
      expect(box.call).to be_nil
      rotation.update!(state: "clearing")
      expect(box.call).to be_present
      web.update!(ssh_keys: nil)
      expect(box.call).to be_nil # nobody knows
      web.update!(ssh_keys_unread: denied)
      expect(box.call).to be_present
    end

    it "is stopped with a new code, only before the switch" do
      instance!("web-1", old, new)
      rotation = console_rotation!
      post stop_console_key_path
      expect(rotation.reload.state).to eq("putting")
      post stop_console_key_path, params: code
      expect(rotation.reload.state).to eq("stopping")
      get ssh_keys_path
      expect([ status, acts, console_line.at_css("small").text ]).to eq([ "New key is being removed", [], "#{old.first(15)}…" ])
      rotation.update!(state: "switched")
      travel 1.minute
      post stop_console_key_path, params: { second_factor_code: totp_code(secret) }
      expect(flash[:alert]).to include("can only be finished")
    end

    it "says what the old key waits for after the switch" do
      web = instance!("web-1", old, new)
      rotation = console_rotation!("switched", confirmed: [ web.id ])
      get ssh_keys_path
      expect([ status, acts ]).to eq([ "Backing up the console's database The old key goes after that", [] ])
      rotation.update!(note: "The backup failed")
      get ssh_keys_path
      expect([ status, acts ]).to eq([ "Both keys work The backup failed", [ "Try again" ] ])
      rotation.update!(state: "clearing", note: nil)
      get ssh_keys_path
      expect(status).to eq("Old key is being removed")
      web.update!(ssh_keys_note: "Can't reach web-1")
      get ssh_keys_path
      expect(status).to eq("Old key is being removed web-1: Can't reach web-1")
      instance!("db-1", old, new, ssh_keys_note: "No")
      get ssh_keys_path
      expect(status).to eq("Old key is being removed It's still on db-1 and web-1")
      rotation.update!(note: "It was rejected")
      get ssh_keys_path
      expect([ status, acts ]).to eq([ "Old key is being removed It was rejected", [ "Try again" ] ])
      OperatorAllowlistEntry.find_or_create_by!(email: operator.email)
      rotation.change.update_columns(state: "rejected")
      rotation.update!(removal_change_id: rotation.change_request_id)
      get ssh_keys_path
      expect(console_line.at_css("form")["action"]).to eq(remove_console_key_again_path)
      post remove_console_key_again_path
      expect(rotation.reload.removal_change_id).to eq(rotation.change_request_id)
      post remove_console_key_again_path, params: code
      expect(rotation.reload.removal_change_id).to be > rotation.change_request_id
      rotation.removal_change.update_columns(state: "rejected")
      rotation.update!(removal_change_id: rotation.change_request_id)
      rotation.change.update_columns(state: "waiting_for_approval")
      get ssh_keys_path
      expect(status).to eq("Old key is being removed Taking it off main waits for your approval")
    end
  end
end
