require "rails_helper"

# OPNsense's aliases read, read-only, for the Access card (ACCESS-EGRESS, FR-6.5).
RSpec.describe Runs::AliasSyncJob do
  let(:operator) { create(:operator) }
  let(:credential) { "#{'k' * 20}:#{'s' * 40}" }
  let(:url) { "https://opnsense.lan/api/firewall/alias/search_item?current=1&rowCount=-1" }

  def opnsense = Integration.transaction { Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: %w[key secret].zip(credential.split(":")).to_h, actor: operator) }

  def sync = Runs.sync_aliases!(actor: operator).tap { described_class.perform_now(_1.id) }.reload

  def rows(*list) = stub_request(:get, url).with(headers: { "Authorization" => "Basic #{Base64.strict_encode64(credential)}" }).to_return(status: 200, body: { rows: list }.to_json)

  it "records the owner's aliases with the key, never OPNsense's own or the console's, and marks one gone as missing" do
    opnsense
    OpnsenseAlias.create!(name: "deleted_one", alias_type: "host", seen_at: 2.days.ago)
    rows({ name: "fastly_public", type: "urljson", description: "Fastly edge", content: "" },
         { name: "github_meta", type: "urltable", content: "a\nb" },
         { name: "opw_fleet", type: "host" }, { name: "__lan_network", type: "internal" }, { name: "bogons", type: "external" }, { name: "bad name!", type: "host" })
    run = sync
    expect(run).to have_attributes(state: "succeeded", summary: "Read 6 aliases from OPNsense; recorded 2 of the owner's.")
    expect(OpnsenseAlias.present.order(:name).pluck(:name, :alias_type, :entries)).to eq([ [ "fastly_public", "urljson", 0 ], [ "github_meta", "urltable", 2 ] ])
    expect(OpnsenseAlias.find_by!(name: "deleted_one")).to be_missing
    expect(run.log_lines.pluck(:text).join).not_to include("k" * 20)

    rows({ name: "deleted_one", type: "host" })
    sync
    expect(OpnsenseAlias.find_by!(name: "deleted_one")).not_to be_missing
    expect(OpnsenseAlias.find_by!(name: "github_meta")).to be_missing
  end

  it "fails, saying why, without OPNsense set up, on a refusal, an answer that isn't a list, and an unreachable firewall" do
    expect(sync).to have_attributes(state: "failed")
    opnsense
    stub_request(:get, url).to_return(status: 403, body: "{}")
    expect(sync.log_lines.last.text).to eq("Failed: OPNsense refused the console's key (HTTP 403)")
    stub_request(:get, url).to_return(status: 200, body: { total: 0 }.to_json)
    expect(sync.log_lines.last.text).to eq("Failed: OPNsense's alias list had no rows")
    stub_request(:get, url).to_return(status: 200, body: "<html>")
    expect(sync.log_lines.last.text).to eq("Failed: OPNsense's alias list isn't JSON")
    stub_request(:get, url).to_raise(Errno::ECONNREFUSED)
    expect(sync.log_lines.last.text).to start_with("Failed: ")
    Integration.for("opnsense").update_columns(credential_box: "garbage")
    expect(sync.log_lines.last.text).to eq("Failed: OPNsense's saved credential can't be opened by this worker: save it again in Settings, Integrations")
  end

  it "is scheduled daily once OPNsense is set up, one read at a time" do
    expect { AliasSyncScheduleJob.perform_now }.not_to change(Run, :count)
    opnsense
    expect { AliasSyncScheduleJob.perform_now }.to change(Run, :count).by(1)
    expect(Runs.sync_aliases!(actor: operator)).to be_nil
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production").fetch("sync_aliases")
    expect(schedule).to eq("class" => "AliasSyncScheduleJob", "schedule" => "20 5 * * * Etc/UTC")
  end
end
