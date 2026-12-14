require "rails_helper"

# The zones Request VM offers (VM-DNS-ZONE): from the Cloudflare integration's last passing check, read from its row.
RSpec.describe Integrations::Cloudflare do
  it "offers the zones the last passing check read DNS in, still allowed, by name" do
    integration = cloudflare_checked!("hostilecity.net", "getshadetree.com", ids: { "hostilecity.net" => "a" * 32, "getshadetree.com" => "b" * 32 })
    expect(described_class.zones).to eq([ described_class::Zone.new(name: "getshadetree.com", id: "b" * 32), described_class::Zone.new(name: "hostilecity.net", id: "a" * 32) ])
    expect(described_class.refusal).to be_nil

    integration.update_columns(settings: { "zones" => [ "hostilecity.net" ] }) # taken off the allowlist since the check
    expect(described_class.zones.map(&:name)).to eq([ "hostilecity.net" ])
    integration.update_columns(check_results: integration.check_results + [ { "ok" => true, "text" => "Sees no zone outside hostilecity.net" } ])
    expect(described_class.zones.map(&:name)).to eq([ "hostilecity.net" ]) # results without a zone add none
  end

  it "offers none without a passing check that speaks for the saved token, and says why" do
    expect(described_class.zones).to be_nil # not set up
    expect(described_class.refusal).to eq("Cloudflare isn't checked yet: run its connection test in Settings, Integrations.")
    integration = cloudflare_checked!("hostilecity.net", state: "failed")
    expect(described_class.zones).to be_nil
    expect(described_class.refusal).to eq("Cloudflare's last connection test failed: fix it in Settings, Integrations, and test again.")
    integration.update_columns(last_check_state: "passed", last_checked_at: integration.credential_set_at - 1.minute)
    expect(described_class.zones).to be_nil # a token saved after it
    integration.update_columns(last_checked_at: integration.credential_set_at)
    expect(described_class.zones.map(&:name)).to eq([ "hostilecity.net" ])
  end
end
