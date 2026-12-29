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
end
