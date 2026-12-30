require "rails_helper"

# The connection test as a run (P1-INTEGRATIONS, FR-S.5): on the worker, the only place a credential is opened.
RSpec.describe Runs::IntegrationCheckJob do
  let(:operator) { create(:operator) }
  let(:token) { "fleet-svc-#{'e' * 32}" }
  let(:integration) { Integration.for("fleet_cmdb") }
  let(:hosts) { "https://fleet.lan/api/operator/v1/hosts?hostname=console-integration-check.invalid" }

  before do
    Integration.transaction { integration.change!(settings: { url: "https://fleet.lan", dashboard_url: "https://fleet.example.com" }, secret: token, actor: operator) }
    # The scope probes (ADR 0015 as amended): past the scope check for every scope the console uses, hosts:reenroll among them.
    stub_request(:post, %r{\Ahttps://fleet.lan/api/operator/v1/hosts(/\d+/(retire|reenroll))?\z}).to_return(status: 404, body: "{}")
  end

  let(:passed) do
    [ "Reads hosts through Fleet Security's operator API", "Holds hosts:preregister, hosts:retire, and hosts:reenroll, to pre-register, retire and re-enroll its own hosts" ]
  end

  # As Settings starts one: the run becomes the integration's latest test.
  def start = Runs.start!(job_type: "integration_check", parameters: { integration: "fleet_cmdb" }, actor: operator).tap { integration.update!(last_check_run: _1) }

  def lines(run) = run.log_lines.pluck(:text)

  it "is a catalog job with one closed parameter" do
    expect(Runs.job_types).to include("integration_check")
    expect { Runs.start!(job_type: "integration_check", parameters: { integration: "aws" }, actor: operator) }
      .to raise_error(Runs::Refused) { expect(_1.errors).to eq("integration" => "must be one of vsphere, vsphere_network, github_app, cloudflare, state_bucket, fleet_cmdb, opnsense, vm_access, backup_bucket") }
  end

  it "opens the credential, tests, records the result on the integration, and tells the open page" do
    stub_request(:get, hosts).to_return(status: 200, body: "[]")
    run = start
    expect { described_class.perform_now(run.id) }
      .to have_broadcasted_to(Turbo::StreamsChannel.send(:stream_name_from, [ integration, :check ])).twice # its card, and the button
    expect(run.reload.state).to eq("succeeded")
    expect(integration.reload).to have_attributes(last_check_run: run, last_check_state: "passed", status: :passed,
                                                  check_results: passed.map { { "ok" => true, "text" => _1 } })
    expect(lines(run)).to eq([ "Testing Fleet Security", *passed.map { "OK: #{_1}" } ])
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
    expect(integration.reload.check_results).to eq([ { "ok" => false, "text" => "Fleet Security has no saved credential" } ])

    integration.update_columns(credential_box: CredentialBox.seal(token, context: "integration:github"), credential_set_at: Time.current)
    run = start
    described_class.perform_now(run.id)
    expect(lines(run)).to eq([ "Failed: The saved credential can't be opened: it was saved for another address or another key. Save it again" ])
  end

  it "won't open the credential for an address it wasn't saved for, even when the database says so (R73-1)" do
    integration.update_columns(settings: { "url" => "https://attacker.example" })
    run = start
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "records a failure for a worker with no key and for a credential it can't mask" do
    allow(CredentialBox).to receive(:open).and_raise(CredentialBox::NoKey, "CREDENTIALS_PRIVATE_KEY is not set")
    described_class.perform_now(start.id)
    expect(integration.reload.check_results.sole["text"]).to eq("This worker has no key to open credentials (CREDENTIALS_PRIVATE_KEY)")
    allow(CredentialBox).to receive(:open).and_return("tiny")
    described_class.perform_now(start.id)
    expect(integration.reload.check_results.sole["text"]).to eq("The saved credential can't be kept out of the log: save it again")
  end

  it "records a test that broke on something unexpected as failed, never keeping an old pass (R73-2)" do
    integration.update_columns(last_check_state: "passed", last_success_at: 1.day.ago)
    stub_request(:get, hosts).to_return(status: 200, body: "[]")
    allow_any_instance_of(Integrations::Checks::FleetCmdb).to receive(:checks).and_raise(NoMethodError, "undefined method for #{token}")
    allow(Rails.error).to receive(:report).and_call_original
    run = start
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "check_failed")
    expect(integration.reload).to have_attributes(status: :failed, check_results: [ { "ok" => false, "text" => "The test stopped on an unexpected error (NoMethodError)" } ])
    # Reported to Sentry when it is set up (ADR 0019), which withholds the message holding the token.
    expect(Rails.error).to have_received(:report).with(kind_of(NoMethodError), hash_including(handled: true, source: "integrations"))
  end

  it "keeps a test's result only while it is the latest, so an older test can't speak for a newer save (R73-3)" do
    stub_request(:get, hosts).to_return(status: 200, body: "[]")
    older = start
    newer = start
    described_class.perform_now(older.id)
    expect(older.reload.state).to eq("succeeded")
    expect(lines(older).last).to eq("A newer test replaced this one, so Settings shows that one's result")
    expect(integration.reload).to have_attributes(last_check_run: newer, last_check_state: nil, status: :checking)
  end

  it "makes no request when the run was already claimed, and still tells the page" do
    run = start
    run.update_columns(state: "cancelled", finished_at: Time.current)
    expect { described_class.perform_now(run.id) }.to have_broadcasted_to(Turbo::StreamsChannel.send(:stream_name_from, [ integration, :check ])).twice
    expect(a_request(:any, //)).not_to have_been_made
  end

  # CLOUDFLARE-TUNNEL-SERVICE: the page's lines and the install read the same saved results, so "Lists Cloudflare Tunnels" in
  # green and a refusal of the tunnel's install can't both be there: not with the account's ID in the token either, as
  # only the whole token is masked, nor once another token is saved, whose own test the page then waits for.
  describe "of Cloudflare, and the tunnel's install", type: :request do
    let(:api) { "https://api.cloudflare.com/client/v4" }
    let(:account) { "fedcba9876543210fedcba9876543210" }
    let(:cloudflare) { Integration.for("cloudflare") }

    def json(body, status: 200) = { status:, body: body.to_json, headers: { "Content-Type" => "application/json" } }

    def save!(token)
      Integration.transaction { cloudflare.change!(settings: { zones: "example.net" }, secret: token, actor: operator) && start_cloudflare }
    end

    def start_cloudflare = Runs.start!(job_type: "integration_check", parameters: { integration: "cloudflare" }, actor: operator).tap { cloudflare.update!(last_check_run: _1) }

    def shown
      sign_in_operator
      get edit_integration_path("cloudflare")
      Nokogiri::HTML(response.body).css("section[aria-labelledby=check_heading] li").map { _1.text.squish }
    end

    before do
      stub_request(:get, "#{api}/user/tokens/verify").to_return(json({ result: { status: "active" } }))
      stub_request(:get, %r{/zones\?}).to_return(json({ result: [ { name: "example.net", id: "zone-1", account: { id: account, name: "example" } } ], result_info: { total_pages: 1 } }))
      stub_request(:get, %r{/dns_records}).to_return(json({ result: [] }))
      stub_request(:get, "#{api}/zones/zone-1").to_return(json({ result: { account: { id: account } } }))
      stub_request(:get, %r{/access/}).to_return(json({ result: [] }))
      stub_request(:get, %r{/cfd_tunnel}).to_return(json({ result: [] }))
    end

    it "agree: listed in green, it is not refused, and refused, it isn't" do
      described_class.perform_now(save!("cf-#{account}-token").id)
      expect(cloudflare.reload).to have_attributes(status: :passed)
      expect(Integrations::Cloudflare.account_id).to eq(account)
      expect(Integrations::Cloudflare.tunnel_refusal).to be_nil
      expect(shown).to include("Lists Cloudflare Tunnels in the zones' account")

      stub_request(:get, %r{/cfd_tunnel}).to_return(json({ errors: [ { message: "Authentication error" } ] }, status: 403))
      described_class.perform_now(start_cloudflare.id)
      expect(cloudflare.reload).to have_attributes(status: :passed) # the whole test still passes
      expect(shown.last).to start_with("Optional: can't list Cloudflare Tunnels")
      expect(Integrations::Cloudflare.tunnel_refusal).to start_with("The Cloudflare token lacks Account › Cloudflare Tunnel › Edit")

      stub_request(:get, %r{/cfd_tunnel}).to_return(json({ result: [] }))
      described_class.perform_now(start_cloudflare.id)
      travel 1.minute
      waiting = save!("cf-another-token-#{'d' * 20}")
      expect(shown).to be_empty # its own test hasn't run
      expect(Integrations::Cloudflare.tunnel_refusal).to eq("Cloudflare isn't checked yet: run its connection test in Settings, Integrations.")
      waiting.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current)
      cloudflare.reload
      expect(shown).to be_empty
    end
  end
end
