require "rails_helper"

# What Detach takes from the ESXi host's last Test (VOLUME-DELETE-ATTACHED).
RSpec.describe Integrations::RemoveDisk do
  def tested!(facts, state: "passed", at: nil)
    Integration.transaction { Integration.for("vsphere").change!(settings: { server: "esxi.lan", user: "svc-console" }, secret: "vsphere-#{'p' * 20}", actor: Audit::SYSTEM) } unless Integration.for("vsphere").set_up?
    Integration.for("vsphere").update_columns(last_check_state: state, last_checked_at: at || Integration.for("vsphere").credential_set_at, check_results: [ { "ok" => true, "text" => "Signed in" }, { "ok" => true, "text" => "x", "remove_disk" => facts }.compact ])
  end

  def said = [ described_class.held, described_class.way ]

  it "is whether the privilege is held and the way that worked, from a passing Test of the credential saved now" do
    expect(said).to eq([ nil, nil ])
    tested!({ "held" => "yes", "way" => "instance" })
    expect(said).to eq(%w[yes instance])
    tested!({ "held" => "no", "way" => "roles" })
    expect(said).to eq(%w[no roles])
    tested!({ "held" => "unknown", "way" => "roles" })
    expect(said).to eq([ "unknown", nil ])
  end

  it "is nothing after a failed Test, one before the credential, or one from before it was asked" do
    tested!({ "held" => "yes", "way" => "instance" }, state: "failed")
    expect(said).to eq([ nil, nil ])
    tested!({ "held" => "yes", "way" => "instance" }, at: 1.day.ago)
    expect(said).to eq([ nil, nil ])
    tested!(nil)
    expect(said).to eq([ nil, nil ])
  end
end
