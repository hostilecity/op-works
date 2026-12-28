require "rails_helper"

# Settings → SSH keys (SSH-KEYS; mockup keys-settings.html).
RSpec.describe "SSH keys", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def rows = page.css(".tn.c-key").map { |row| [ row.at_css("strong").text, row.at_css(".stt").text.squish ] }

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
    expect(rows).to eq([ [ "laptop", "Not on web-1 On 0 of 2" ], [ "Console", "On 1 of 2 db-1: it's off" ], [ "payments", "No instances" ], [ "shop", "On 1 of 2 db-1: it's off" ] ])
    Instance.find_by!(name: "db-1").update!(ssh_keys_unread: nil)
    get ssh_keys_path
    expect(rows.second).to eq([ "Console", "On 1 of 2 Not known for db-1" ])
    Instance.find_by!(name: "db-1").update!(ssh_keys_unread: "Can't reach db-1")
    get ssh_keys_path
    expect(rows.second).to eq([ "Console", "On 1 of 2 Can't reach db-1" ])
    Instance.find_by!(name: "web-1").update!(tenant: "payments")
    Instance.find_by!(name: "db-1").update!(ssh_keys: [ { "fingerprint" => deploy } ], ssh_keys_read_at: nil)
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
