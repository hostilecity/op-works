require "rails_helper"

RSpec.describe NetworkSetting do
  # Beside a release from before, or after a rollback to it: that one still writes the column.
  it "leaves vpn_interface alone, whatever a release from before wrote there, until a migration drops it" do
    expect(described_class.connection.columns(:network_settings).map(&:name)).to include("vpn_interface")
    described_class.connection.execute("INSERT INTO network_settings (read_at, created_at, updated_at, vpn_interface) VALUES (now(), now(), now(), 'opt20')")
    settings = Runs::TerraformPlan.new("format_version" => "1.2", "variables" => { "tenant_baseline" => { "value" => { "dns" => { "net" => "10.0.0.53", "port" => 53, "protocol" => "UDP" } } } })
    expect(described_class.record!(settings)).to have_attributes(baseline: { "dns" => { "net" => "10.0.0.53", "port" => "53", "protocol" => "UDP" } })
    expect(described_class.latest).not_to respond_to(:vpn_interface)
  end
end
