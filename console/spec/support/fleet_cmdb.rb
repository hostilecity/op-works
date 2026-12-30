# Fleet Security's public dashboard address is the integration's own setting (owner, 2026-12-17), saved with the rest:
# specs that only need links set it with this. nil takes it out, as on an integration saved before the field existed.
module FleetCmdbHelpers
  def fleet_cmdb_dashboard!(url = "https://fleet.example.com")
    integration = Integration.for("fleet_cmdb")
    integration.update!(settings: integration.settings.to_h.merge("dashboard_url" => url).compact)
  end

  # Fleet Security's agent releases as Integrations::FleetReleases reads them: GitHub's agent-v tags, and the manifests
  # Fleet Security serves at url (served: the versions it has; the others answer 404).
  def stub_fleet_releases(url: "https://fleet.example.lan", tags: %w[0.1.1 0.2.0 0.3.0], served: tags)
    refs = tags.map { { ref: "refs/tags/agent-v#{_1}", object: { sha: "a" * 40, type: "commit" } } }
    stub_request(:get, Integrations::FleetReleases::TAGS).to_return(status: 200, body: refs.to_json, headers: { "Content-Type" => "application/json" })
    tags.each do |version|
      stub_request(:get, "#{url}/api/v1/releases/#{version}/manifest").to_return(status: served.include?(version) ? 200 : 404, body: "{}")
    end
  end
end

RSpec.configure { |config| config.include FleetCmdbHelpers }
