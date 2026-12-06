# fleet-cmdb's public dashboard address, which the console must know before it writes to fleet-cmdb (ADR 0015, review
# R107-N3): specs that pre-register or retire hosts set it with this.
module FleetCmdbHelpers
  def stub_fleet_cmdb_dashboard(url = "https://fleet.example.com")
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:fleet_cmdb_dashboard_url).and_return(url)
  end
end

RSpec.configure { |config| config.include FleetCmdbHelpers }
