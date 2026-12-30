require "rails_helper"

# The fleet agent releases an install may choose (owner, 2026-12-17): Fleet Security's agent-v tags on GitHub, the newest
# first, kept to those Fleet Security serves; stubbed with WebMock.
RSpec.describe Integrations::FleetReleases do
  let(:settings) { { "url" => "https://fleet.example.lan", "certificate_sha256" => nil } }
  let(:tags) { Integrations::FleetReleases::TAGS }

  def offer(**options) = described_class.offer(settings:, **options)

  it "offers the releases Fleet Security serves, newest first, leaving out pre-releases and other tags" do
    stub_fleet_releases(tags: %w[0.1.1 0.10.0 0.2.0 0.9.1], served: %w[0.1.1 0.2.0 0.10.0])
    stub_request(:get, tags).to_return(status: 200, body: [ "0.1.1", "0.10.0", "0.2.0", "0.9.1", "1.3.0-rc.1" ].map { { ref: "refs/tags/agent-v#{_1}" } }
                                                         .push({ ref: "refs/tags/agent-vx" }, "not a ref").to_json)
    found = offer
    expect(found).to have_attributes(versions: %w[0.10.0 0.2.0 0.1.1], problem: nil, latest: "0.10.0")
    expect(found.include?("0.2.0")).to be(true)
    expect(found.include?("0.9.1")).to be(false) # tagged, but Fleet Security hasn't imported it
    expect(a_request(:get, %r{/releases/1\.3\.0-rc\.1/})).not_to have_been_made
  end

  it "checks only the newest few tags, and keeps them to those the image family supports (ADR 0020)" do
    versions = (1..7).map { "0.#{_1}.0" }
    stub_fleet_releases(tags: versions)
    expect(offer.versions).to eq(%w[0.7.0 0.6.0 0.5.0 0.4.0 0.3.0])
    expect(a_request(:get, %r{/releases/0\.1\.0/})).not_to have_been_made
    allow(ImageFamilies).to receive(:[]).with("debian13").and_return(ImageFamilies["debian13"].with(fleet_agent_since: "0.6.0"))
    expect(offer(family: "debian13").versions).to eq(%w[0.7.0 0.6.0])
    allow(ImageFamilies).to receive(:[]).with("debian13").and_return(ImageFamilies["debian13"].with(fleet_agent_since: "0.8.0"))
    expect(offer(family: "debian13")).to have_attributes(versions: [], problem: "Fleet Security serves no agent release that supports Debian 13")
  end

  it "says why there are none when the releases can't be read, never guessing" do
    expect(described_class.offer(settings: {}).problem).to eq("Fleet Security's API address isn't saved in Settings, Integrations")
    stub_request(:get, tags).to_return(status: 403, body: "{}")
    expect(offer.problem).to eq("GitHub answered HTTP 403 for hostilecity/fleet-security's release tags")
    stub_request(:get, tags).to_return(status: 200, body: "{}")
    expect(offer.problem).to eq("GitHub's answer for hostilecity/fleet-security's release tags wasn't a list")
    stub_request(:get, tags).to_return(status: 200, body: "not json")
    expect(offer.problem).to eq("Couldn't reach GitHub for hostilecity/fleet-security's release tags (the answer (HTTP 200) wasn't JSON)")
    stub_request(:get, tags).to_return(status: 200, body: [].to_json)
    expect(offer.problem).to eq("hostilecity/fleet-security on GitHub has no agent release tag")
    stub_fleet_releases(tags: %w[0.1.1 0.2.0], served: [])
    expect(offer.problem).to eq("Fleet Security serves none of the newest agent releases (0.2.0, 0.1.1): import one on its Agents page")
    stub_request(:get, "https://fleet.example.lan/api/v1/releases/0.2.0/manifest").to_return(status: 429, body: "{}")
    expect(offer.problem).to eq("Fleet Security answered HTTP 429 for release 0.2.0") # one it couldn't tell about: no list that might skip the latest
    stub_request(:get, "https://fleet.example.lan/api/v1/releases/0.2.0/manifest").to_timeout
    expect(offer).to have_attributes(versions: [], problem: start_with("Couldn't reach Fleet Security ("))
    expect { described_class.versions(settings:) }.to raise_error(described_class::Unreadable, /Couldn't reach Fleet Security/)
  end

  # Review of #337: unauthenticated, GitHub allows 60 an hour per address.
  it "says when GitHub's unauthenticated limit is used up, and until when" do
    stub_request(:get, tags).to_return(status: 403, body: "{}", headers: { "x-ratelimit-remaining" => "0", "x-ratelimit-reset" => Time.utc(2026, 12, 17, 21, 42).to_i.to_s })
    expect(offer.problem).to eq("GitHub's unauthenticated limit (60/hour) is used up until 21:42 UTC")
    stub_request(:get, tags).to_return(status: 429, body: "{}", headers: { "x-ratelimit-remaining" => "0" })
    expect(offer.problem).to eq("GitHub's unauthenticated limit (60/hour) is used up")
    stub_request(:get, tags).to_return(status: 403, body: "{}", headers: { "x-ratelimit-remaining" => "12" })
    expect(offer.problem).to eq("GitHub answered HTTP 403 for hostilecity/fleet-security's release tags")
  end

  it "keeps a reading for five minutes, and why one failed for a minute, so a page drawn again doesn't ask again" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    stub_request(:get, tags).to_return(status: 500, body: "{}")
    expect(offer.problem).to eq("GitHub answered HTTP 500 for hostilecity/fleet-security's release tags")
    stub_fleet_releases(tags: %w[0.2.0])
    expect(offer.problem).to eq("GitHub answered HTTP 500 for hostilecity/fleet-security's release tags") # kept: not asked again
    expect(a_request(:get, tags)).to have_been_made.once
    travel(61.seconds) do
      expect(offer.versions).to eq(%w[0.2.0])
      stub_request(:get, tags).to_return(status: 500, body: "{}")
      expect(offer.versions).to eq(%w[0.2.0]) # kept
    end
    expect(a_request(:get, tags)).to have_been_made.twice
  end

  it "sends no credential, and checks Fleet Security's certificate against the integration's pin" do
    pin = ([ "AB" ] * 32).join(":")
    stub_fleet_releases(tags: %w[0.2.0])
    unpinned = Integrations::Http.new(timeout: 4)
    expect(Integrations::Http).to receive(:new).with(timeout: 4).and_return(unpinned) # GitHub's tags
    expect(Integrations::Http).to receive(:new).with(pin:, timeout: 4).and_return(unpinned) # WebMock has no certificate to pin
    expect(offer(settings: settings.merge("certificate_sha256" => pin)).versions).to eq(%w[0.2.0])
    expect(a_request(:get, %r{fleet.example.lan}).with { _1.headers.key?("Authorization") }).not_to have_been_made
  end

  it "reads the saved integration's settings when none are given" do
    Integration.for("fleet_cmdb").update!(settings: settings)
    stub_fleet_releases(tags: %w[0.2.0])
    expect(described_class.offer.versions).to eq(%w[0.2.0])
  end
end
