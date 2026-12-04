require "rails_helper"

# The connection test as a run (P1-INTEGRATIONS, FR-S.5): on the worker, the only place a credential is opened.
RSpec.describe Runs::IntegrationCheckJob do
  let(:operator) { create(:operator) }
  let(:token) { "fleet-svc-#{'e' * 32}" }
  let(:integration) { Integration.for("fleet_cmdb") }
  let(:hosts) { "https://fleet.lan/api/operator/v1/hosts?hostname=console-integration-check.invalid" }

  before { Integration.transaction { integration.change!(settings: { url: "https://fleet.lan" }, secret: token, actor: operator) } }

  def start = Runs.start!(job_type: "integration_check", parameters: { integration: "fleet_cmdb" }, actor: operator)

  def lines(run) = run.log_lines.pluck(:text)

  it "is a catalog job with one closed parameter" do
    expect(Runs.job_types).to include("integration_check")
    expect { Runs.start!(job_type: "integration_check", parameters: { integration: "aws" }, actor: operator) }
      .to raise_error(Runs::Refused) { expect(_1.errors).to eq("integration" => "must be one of vsphere, github, cloudflare, state_bucket, fleet_cmdb") }
  end

  it "opens the credential, tests, records the result on the integration, and tells the open page" do
    stub_request(:get, hosts).to_return(status: 200, body: "[]")
    run = start
    expect { described_class.perform_now(run.id) }
      .to have_broadcasted_to(Turbo::StreamsChannel.send(:stream_name_from, [ integration, :check ]))
    expect(run.reload.state).to eq("succeeded")
    expect(integration.reload).to have_attributes(last_check_run: run, last_check_state: "passed", status: :passed,
                                                  check_results: [ { "ok" => true, "text" => "Reads hosts through fleet-cmdb's operator API" } ])
    expect(lines(run)).to eq([ "Testing fleet-cmdb", "OK: Reads hosts through fleet-cmdb's operator API" ])
  end

  it "fails the run as check_failed when a check fails, keeping the credential out of the log and the results" do
    stub_request(:get, hosts).to_return(status: 403, body: { error: { message: "#{token} lacks hosts:read" } }.to_json)
    run = start
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "check_failed")
    expect(lines(run).last).to eq("Failed: 1 of 1 checks failed")
    expect(integration.reload.check_results.to_json + lines(run).join).not_to include(token)
    expect(integration.check_results.sole["text"]).to include("[api_token] lacks hosts:read")
  end

  it "beats while it tests, so a slow provider isn't taken for a stopped worker" do
    stub_request(:get, hosts).to_return(status: 200, body: "[]")
    run = start
    expect_any_instance_of(Run).to receive(:beat!).at_least(:once).and_call_original
    described_class.perform_now(run.id)
  end

  it "fails at once, saying why on the page, when there is no credential or it can't be opened" do
    integration.update_columns(credential_box: nil, credential_set_at: nil)
    run = start
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(integration.reload.check_results).to eq([ { "ok" => false, "text" => "fleet-cmdb has no saved credential" } ])

    integration.update_columns(credential_box: CredentialBox.seal(token, context: "integration:github"), credential_set_at: Time.current)
    run = start
    described_class.perform_now(run.id)
    expect(lines(run)).to eq([ "Failed: The saved credential can't be opened with this worker's key: save it again" ])
  end

  it "makes no request when the run was already claimed, and still tells the page" do
    run = start
    run.update_columns(state: "cancelled", finished_at: Time.current)
    expect { described_class.perform_now(run.id) }.to have_broadcasted_to(Turbo::StreamsChannel.send(:stream_name_from, [ integration, :check ]))
    expect(a_request(:any, //)).not_to have_been_made
  end
end
