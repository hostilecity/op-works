require "rails_helper"

# Settings → Integrations (P1-INTEGRATIONS, FR-S.5; NEW-LOOK, mockup settings-v3.html).
RSpec.describe "Integrations", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  # An integration's row: [name, what it is for, connects to, last worked, key age, status].
  def row(provider) = page.at_css("#integration_#{provider}").then { |row| [ "strong", ".who small", ".to", ".at", ".ag", ".stt" ].map { row.at_css(_1).text.squish } }

  let(:token) { "cf-token-#{'f' * 40}" }
  let!(:totp_secret) { enrol_second_factor(operator).first }

  # Each save needs a new code (owner, 2026-12-22), and a code works once.
  def save(provider = "cloudflare", settings: { zones: "example.net" }, secret: token, code: nil)
    travel 30.seconds unless code
    code ||= totp_code(totp_secret)
    patch integration_path(provider), params: { integration: { settings:, secret: }, second_factor_code: code }
  end

  it "names the instances with an earlier key on Instance access, and says nothing while there are none" do
    vm_access!
    get edit_integration_path("vm_access")
    expect(page.at_css("#earlier_key")).to be_nil
    made = %w[db-1 web-1].map { Instance.create!(tenant: "legacy/fleet", name: _1, address: "module.#{_1}", in_git: true, in_state: true, console_key: console_key(:second)) }
    get edit_integration_path("vm_access")
    expect(page.at_css("#earlier_key").text.squish).to eq("db-1, web-1 have an earlier key. The console can’t sign in to them until this one is added there.")
    expect(page.css("#earlier_key a").map { _1["href"] }).to eq(made.map { instance_path(_1) })
    made.last.destroy!
    get edit_integration_path("vm_access")
    expect(page.at_css("#earlier_key").text.squish).to eq("db-1 has an earlier key. The console can’t sign in to it until this one is added there.")
  end

  it "lists every provider with its status, last successful check and credential age, under Settings" do
    Integration.transaction { Integration.for("cloudflare").change!(settings: { zones: "example.net" }, secret: token, actor: operator) }
    Integration.for("cloudflare").update!(last_check_state: "failed", last_checked_at: 1.minute.from_now, last_success_at: Time.utc(2026, 12, 2, 9, 15),
                                      check_results: [ { "ok" => true, "text" => "Reads it" }, { "ok" => false, "text" => "Can also write to x/y" } ])
    get integrations_path
    expect(response).to have_http_status(:ok)
    expect(page.at_css("nav[aria-label=Main] a[aria-current=page]").text.squish).to eq("Settings")
    expect(page.css(".tn strong").map(&:text)).to eq([ "ESXi host", "ESXi host networking", "GitHub", "Cloudflare", "State bucket", "Fleet Security", "OPNsense", "Instance access (SSH)", "Backup bucket" ])
    expect(page.at_css("h1 + p").text).to eq("1 of 9 set up, 1 not working")
    expect(row("cloudflare")).to eq([ "Cloudflare", "Names, tunnels and access", "example.net", "2 December", "Less than a minute", "Not working Can also write to x/y" ])
    expect(page.at_css("#integration_cloudflare time")["title"]).to eq("2 Dec 09:15 UTC")
    expect(page.at_css("#integration_cloudflare a.hit")["href"]).to eq(edit_integration_path("cloudflare"))
    expect(row("vsphere")).to eq([ "ESXi host", "Creates and changes instances", "—", "Never", "—", "Not set up" ])
    expect(page.css("turbo-cable-stream-source").size).to eq(1)
    expect(response.body).not_to include(token)
  end

  it "shows rotation, an expiry close by, an untested change and a running test in the list" do
    Integration.transaction { Integration.for("cloudflare").change!(settings: { zones: "example.net" }, secret: token, actor: operator) }
    Integration.for("cloudflare").update_columns(credential_set_at: 200.days.ago)
    get integrations_path
    expect(row("cloudflare").last(2)).to eq([ "7 months", "Not tested yet Time to replace its key" ])
    expires = 3.days.from_now
    Integration.for("cloudflare").update!(last_check_state: "passed", last_checked_at: Time.current, credential_expires_at: expires)
    get integrations_path
    expect(row("cloudflare").last).to eq("Expires #{expires.utc.strftime('%-d %b %Y')} Time to replace its key")
    Integration.for("cloudflare").update!(credential_expires_at: Time.current.utc.end_of_day)
    get integrations_path
    expect(row("cloudflare").last).to start_with("Expires today")
    run = Runs.start!(job_type: "integration_check", parameters: { integration: "cloudflare" }, actor: operator)
    Integration.for("cloudflare").update!(last_check_run: run)
    get integrations_path
    expect(row("cloudflare").last).to start_with("Testing")
    Integration.for("cloudflare").update!(last_check_run: nil, credential_expires_at: nil, credential_set_at: 1.day.ago, last_success_at: 2.minutes.ago)
    get integrations_path
    expect(row("cloudflare").last(3)).to match([ /\A(Today, \d\d:\d\d UTC|Yesterday)\z/, "1 day", "Connected Tunnels not available" ]) # nothing in that test's results about them
    expect(page.at_css("h1 + p").text).to eq("1 of 9 set up")
  end

  it "says in the list what a Cloudflare token that passes can't be used for (CLOUDFLARE-TUNNEL-SERVICE, CLOUDFLARE-ACCESS-SERVICE)" do
    account = "fedcba9876543210fedcba9876543210"
    integration = cloudflare_checked!("example.net", account:)
    shown = ->(*results) { integration.update_columns(check_results: results) && get(integrations_path) && row("cloudflare").last }
    zone = integration.check_results.first
    tunnels = { "ok" => true, "text" => "Lists Cloudflare Tunnels in the zones' account", "account" => { "id" => account } }
    no_tunnels = { "ok" => false, "optional" => true, "text" => "#{Integrations::Checks::Cloudflare::NO_TUNNELS}: HTTP 403" }
    access = [ { "ok" => true, "text" => "The zones are in account example", "access_account" => { "id" => account, "name" => "example" } },
               { "ok" => false, "optional" => true, "text" => "Optional: can't list Access applications (HTTP 403): give the token #{Integrations::CloudflareAccess::APPS_PERMISSION}, for Cloudflare Access" },
               { "ok" => true, "text" => "Lists identity providers (x): no One-time PIN login method", "access_login" => { "onetimepin" => "no" } } ]
    expect(shown.(zone, tunnels)).to eq("Connected")
    expect(shown.(zone, no_tunnels)).to eq("Connected Tunnels not available")
    expect(shown.(zone, *access, tunnels)).to eq("Connected Access not available")
    expect(shown.(zone, *access, no_tunnels)).to eq("Connected Tunnels and Access not available")
    # Neither permission: a token that was never meant for Access, which is nothing to say for good.
    neither = { "ok" => false, "optional" => true, "text" => "Optional: can't list identity providers (HTTP 403): give the token #{Integrations::CloudflareAccess::IDP_PERMISSION}, for Cloudflare Access" }
    expect(shown.(zone, *access.first(2), neither, tunnels)).to eq("Connected")
    # An outage says nothing of the token, alone or beside a refusal (which could then be of both).
    apps_out, idp_out = [ "Access applications", "identity providers" ].map { { "ok" => false, "optional" => true, "text" => "Optional: couldn't list #{_1}: HTTP 503: test again" } }
    expect(shown.(zone, access.first, apps_out, access.last, tunnels)).to eq("Connected")
    expect(shown.(zone, access.first, apps_out, idp_out, tunnels)).to eq("Connected")
    expect(shown.(zone, *access.first(2), idp_out, tunnels)).to eq("Connected")
    integration.update_columns(last_check_state: "failed")
    expect(shown.(zone, no_tunnels)).to start_with("Not working")
  end

  it "edits one: settings shown, the credential never, the code box, and what the test checks" do
    Integration.transaction { Integration.for("cloudflare").change!(settings: { zones: "example.net" }, secret: token, actor: operator) }
    get edit_integration_path("cloudflare")
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(page.at_css("#integration_settings_zones")["value"]).to eq("example.net")
    secret = page.at_css("#integration_secret")
    expect(secret).to have_attributes(name: "input")
    expect(secret.attributes.transform_values(&:value)).to include("type" => "password", "autocomplete" => "new-password").and(satisfy { !_1.key?("value") })
    expect(secret["placeholder"]).to start_with("Saved less than a minute ago. Leave blank to keep it.")
    expect(response.body).not_to include(token)
    expect(page.at_css("form[data-second-factor]")["action"]).to eq(integration_path("cloudflare"))
    expect(page.at_css('meta[name="turbo-cache-control"]')["content"]).to eq("no-cache") # what is typed there is in no cache
    expect(page.css("section[aria-labelledby=checks_heading] li").map(&:text)).to eq(Integrations::Catalog.fetch("cloudflare").checks)
    expect(page.text).to include("Not tested yet.")
    expect(page.at_css("form[action='#{test_integration_path('cloudflare')}']")).to be_present
  end

  it "shows a key file as a text area, an optional fingerprint for ESXi, and no Test button until it's set up" do
    get edit_integration_path("state_bucket")
    expect(page.at_css("textarea#integration_secret")["placeholder"]).to eq("Not saved yet")
    expect(page.text).to include("Save the settings and credential to test them.")
    expect(page.at_css("form[action='#{test_integration_path('state_bucket')}']")).to be_nil
    get edit_integration_path("vsphere")
    expect(page.at_css("input#integration_settings_certificate_sha256")).to be_present
    get edit_integration_path("fleet_cmdb")
    expect(page.at_css("input#integration_settings_certificate_sha256")).to be_present
  end

  it "saves with a code, seals the credential, audits it by name, and starts a test" do
    freeze_time do
      expect { save }.to change(Run, :count).by(1)
      expect(response).to redirect_to(edit_integration_path("cloudflare"))
      expect(flash[:notice]).to eq("Saved Cloudflare. Testing it now.")
      integration = Integration.for("cloudflare")
      expect(integration.credential).to eq(token)
      run = Run.last
      expect(run).to have_attributes(job_type: "integration_check", parameters: { "integration" => "cloudflare" }, state: "queued")
      expect(integration.last_check_run).to eq(run)
      expect(Runs::IntegrationCheckJob).to have_been_enqueued.with(run.id)
      expect(AuditEvent.find_by!(action: "integration.changed").secrets_changed).to eq([ "api_token" ])
    end
    follow_redirect!
    expect(page.text).to include("Checking")
    expect(page.at_css("turbo-cable-stream-source")).to be_present
  end

  it "tests again without a change, keeping the credential" do
    save
    box = Integration.for("cloudflare").credential_box
    expect { save(secret: "") }.to change(Run, :count).by(1)
    expect(flash[:notice]).to eq("Nothing changed. Testing Cloudflare again.")
    expect(Integration.for("cloudflare").credential_box).to eq(box)
  end

  it "refuses a save without a valid code, saving nothing" do
    save(code: "000000")
    expect(response).to have_http_status(:forbidden)
    expect(Integration.count + Run.count).to eq(0)
  end

  it "shows what to fix, keeping what was typed except the credential" do
    save(settings: { zones: "bad_zone" }, secret: "has spaces in it")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.css("main .field-error").size).to eq(2)
    expect(page.css("[autofocus]").pluck("id")).to eq([ "integration_settings_zones" ])
    expect(page.at_css("#integration_settings_zones")).to have_attributes(attributes: include("aria-invalid"))
    expect(page.at_css("#integration_settings_zones")["value"]).to eq("bad_zone")
    expect(page.at_css("#integration_secret")["value"]).to be_nil
    expect(page.text).to include("Zones bad_zone is not a domain", "API token must be at least 8 characters, with no spaces")
    expect(response.body).not_to include("has spaces in it")
    expect(Integration.count + Run.count).to eq(0)
  end

  it "keeps the saved settings when a change is refused" do
    save
    save(settings: { zones: "bad_zone" }, secret: "")
    expect(Integration.for("cloudflare").settings).to eq("zones" => [ "example.net" ])
  end

  it "tests the saved settings with the button, and only once they're saved" do
    post test_integration_path("cloudflare")
    expect(response).to redirect_to(edit_integration_path("cloudflare"))
    expect(flash[:alert]).to eq("Save Cloudflare's settings and credential first.")
    expect(Run.count).to eq(0)
    save
    expect { post test_integration_path("cloudflare") }.not_to change(Run, :count) # the save's test is still queued (R73-9)
    get edit_integration_path("cloudflare")
    expect(page.at_css("form[action='#{test_integration_path('cloudflare')}'] button")).to satisfy { [ _1.text, _1.key?("disabled") ] == [ "Testing…", true ] }
    Run.update_all(state: "succeeded", finished_at: Time.current)
    expect { post test_integration_path("cloudflare") }.to change(Run, :count).by(1)
  end

  it "makes the credential be typed again when its destination changes, so it's never sent elsewhere (R73-1)" do
    dash = "https://fleet.example.com"
    save("fleet_cmdb", settings: { url: "https://fleet.lan", dashboard_url: dash }, secret: "fleet-svc-#{'a' * 20}")
    box = Integration.for("fleet_cmdb").credential_box
    save("fleet_cmdb", settings: { url: "https://attacker.example", dashboard_url: dash }, secret: "")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.text).to include("Service credential must be typed again: api address changed, and the saved one is sent only where it was saved for")
    expect(Integration.for("fleet_cmdb")).to have_attributes(settings: { "url" => "https://fleet.lan", "dashboard_url" => dash, "certificate_sha256" => nil }, credential_box: box)
    save("fleet_cmdb", settings: { url: "https://fleet.lan", dashboard_url: "https://fleet-dashboard.example.com" }, secret: "") # not where the credential goes
    expect(Integration.for("fleet_cmdb")).to have_attributes(settings: include("dashboard_url" => "https://fleet-dashboard.example.com"), credential_box: box)
    pin = ([ "ab" ] * 32).join
    save("fleet_cmdb", settings: { url: "https://fleet.lan", dashboard_url: dash, certificate_sha256: pin }, secret: "")
    expect(page.text).to include("Service credential must be typed again: certificate fingerprint (sha-256) changed")
    save("fleet_cmdb", settings: { url: "https://fleet.lan", dashboard_url: dash, certificate_sha256: pin }, secret: "fleet-svc-#{'b' * 20}")
    saved = Integration.for("fleet_cmdb")
    expect(saved.settings["certificate_sha256"]).to eq(([ "AB" ] * 32).join(":"))
    expect(saved.credential).to eq("fleet-svc-#{'b' * 20}")
  end

  it "keeps a Fleet Security credential saved before its fingerprint field existed: set up, and it still opens (R100-1)" do
    integration = Integration.for("fleet_cmdb")
    integration.update!(settings: { "url" => "https://fleet.lan", "dashboard_url" => "https://fleet.example.com" }, credential_set_at: Time.current,
                        credential_box: CredentialBox.seal("fleet-svc-#{'c' * 20}", context: "integration:fleet_cmdb|url=https://fleet.lan"))
    expect(integration.reload).to be_set_up
    expect(integration.credential).to eq("fleet-svc-#{'c' * 20}")
    get edit_integration_path("fleet_cmdb")
    expect(page.at_css("form[action='#{test_integration_path('fleet_cmdb')}']")).to be_present
  end

  # Owner, 2026-12-17: Fleet Security's public dashboard address moved from config/console.yml into the integration, as a
  # required field. One saved before it isn't set up, says what to add, and keeps its credential.
  it "shows a Fleet Security integration saved without the public dashboard address as not set up, saying to add it" do
    integration = Integration.for("fleet_cmdb")
    integration.update!(settings: { "url" => "https://fleet.lan", "certificate_sha256" => nil }, credential_set_at: Time.current,
                        credential_box: CredentialBox.seal("fleet-svc-#{'c' * 20}", context: "integration:fleet_cmdb|url=https://fleet.lan"))
    expect(integration.reload).to have_attributes(set_up?: false, status: :not_set_up, missing_fields: [ integration.catalog.field("dashboard_url") ])
    expect(Integrations::FleetCmdb.ready?).to be(false)
    hint = "Not set up: add the public dashboard address, which it was saved without. The saved credential is kept."
    get integrations_path
    expect(row("fleet_cmdb").last).to eq("Not set up Add the public dashboard address, which it was saved without. The saved credential is kept.")
    get edit_integration_path("fleet_cmdb")
    ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "fleet-security-integration.html"), response.body)
    expect(page.at_css("main [role=status]").text.squish).to eq(hint)
    expect(page.at_css("#integration_settings_dashboard_url_hint").text).to start_with("Fleet Security's public dashboard name, https://")
    expect(page.at_css("form[action='#{test_integration_path('fleet_cmdb')}']")).to be_nil # nothing to test until it is set up

    save("fleet_cmdb", settings: { url: "https://fleet.lan", dashboard_url: "https://fleet.lan" }, secret: "") # the guard: never the API's name
    expect(page.at_css("#integration_settings_url_error").text).to eq("API address must be Fleet Security's private agent hostname, not its public dashboard name")
    expect(integration.reload.set_up?).to be(false)
    save("fleet_cmdb", settings: { url: "https://fleet.lan", dashboard_url: "https://fleet.example.com" }, secret: "") # the credential isn't typed again
    expect(integration.reload).to have_attributes(set_up?: true, settings: include("dashboard_url" => "https://fleet.example.com"))
    expect(integration.credential).to eq("fleet-svc-#{'c' * 20}")
    get integrations_path
    expect(page.text).not_to include(hint)
  end

  # Owner, 2026-12-17: the fleet agent release is chosen at install, so Settings, Fleet agent and its tab are gone.
  it "has no Fleet agent settings page or tab any more" do
    get "/settings/fleet-agent"
    expect(response).to have_http_status(:not_found)
    post "/settings/fleet-agent", params: { agent_version_request: { version: "0.2.0" }, second_factor_code: totp_code(totp_secret) }
    expect(response).to have_http_status(:not_found)
    expect(ChangeRequest.count).to eq(0)
    get integrations_path
    expect(page.css("nav[aria-label=Settings] a").map(&:text)).to eq([ "Integrations", "Sizes and capacity", "Service secrets", "SSH keys" ])
  end

  it "refuses malformed parameters without an error page or a strange save (R73-6)" do
    patch integration_path("cloudflare"), params: { integration: "x", second_factor_code: totp_code(totp_secret) }
    expect(response).to have_http_status(:unprocessable_content)
    patch integration_path("cloudflare"), params: { integration: { settings: "x", secret: token }, second_factor_code: totp_code(totp_secret, offset: 1) }
    expect(response).to have_http_status(:unprocessable_content)
    travel 30.seconds
    save(secret: [ token ])
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.text).to include("API token must be text")
    expect(Integration.count).to eq(0)
  end

  it "shows the last test's results, and a test that ended without them" do
    save
    run = Integration.for("cloudflare").last_check_run
    run.update_columns(state: "failed", failure_reason: "check_failed", finished_at: Time.current)
    travel 1.second
    Integration.for("cloudflare").record_check!(run:, results: [ { "ok" => true, "text" => "Reads it" }, { "ok" => false, "text" => "Can also write to x/y" } ])
    get edit_integration_path("cloudflare")
    results = page.css("##{ActionView::RecordIdentifier.dom_id(Integration.for('cloudflare'), :check)} li").map { _1.text.squish }
    expect(results).to eq([ "Reads it", "Can also write to x/y" ])
    expect(page.text).to include("Failed: check failed")
    travel 1.second
    other = Runs.start!(job_type: "integration_check", parameters: { integration: "cloudflare" }, actor: operator)
    other.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current)
    Integration.for("cloudflare").update!(last_check_run: other)
    get edit_integration_path("cloudflare")
    expect(page.css("##{ActionView::RecordIdentifier.dom_id(Integration.for('cloudflare'), :check)} li")).to be_empty
    expect(page.text).to include("Failed: interrupted")
  end

  it "takes OPNsense's key and secret in their own boxes, outside Turbo, and lists its address" do
    get edit_integration_path("opnsense")
    expect(page.css("input[type=password]").map { _1["name"] }).to eq([ "integration[secret][key]", "integration[secret][secret]" ])
    expect(page.at_css("form[action='#{integration_path('opnsense')}']")["data-turbo"]).to eq("false") # a deploy must not lose the answer
    save("opnsense", settings: { url: "https://opnsense.lan" }, secret: { key: "k" * 80, secret: "" })
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.text).to include("API key and secret must be typed together: the API secret is blank")
    expect(response.body).not_to include("k" * 80)
    expect(page.css("input[aria-invalid]").map { _1["id"] }).to eq([ "integration_secret_secret" ])
    save("opnsense", settings: { url: "https://opnsense.lan" }, secret: { key: "k" * 80, secret: "s" * 80 })
    expect(flash[:notice]).to eq("Saved OPNsense. Testing it now.")
    expect(Integration.for("opnsense").credential).to eq("#{'k' * 80}:#{'s' * 80}")
    get integrations_path
    expect(row("opnsense")[2]).to eq("opnsense.lan")
  end

  # RUNNER-REGISTRATION-SCOPE (mockup integrations-github-app.html): the GitHub App, called GitHub, with its App ID, the
  # infrastructure repository and a write-only private key. GITHUB-APP-REPLACES-TOKEN: the fine-grained token's row is gone.
  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  it "saves the GitHub App with a code, its key write-only, and lists it, with no GitHub token" do
    get edit_integration_path("github_app")
    expect(page.at_css("h1").text).to eq("GitHub")
    expect(page.css(".flex-wrap > div > label").map(&:text)).to eq([ "App ID", "Infrastructure repository" ])
    expect(page.at_css("#integration_settings_repository")["placeholder"]).to eq("owner/name")
    expect(page.at_css("#integration_secret")).to have_attributes(name: "textarea").and(satisfy { _1["rows"] == "3" })
    expect(page.at_css("#integration_secret_hint").text).to eq("The .pem file from the app's settings")
    expect(page.at_css("#integration_note").text).to eq("Permissions: Contents, Pull requests, Self-hosted runners, Administration (read/write); Actions, Metadata (read)")
    expect(page.at_css("section[aria-labelledby=checks_heading]")).to be_nil # help kept to a minimum (owner, 2026-12-19)
    expect(page.text).not_to include("write-only", "audit log")
    expect(page.at_css("form[data-second-factor]")["action"]).to eq(integration_path("github_app"))

    save("github_app", settings: { app_id: "12x", repository: "example-org/infra" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----
x
-----END OPENSSH PRIVATE KEY-----")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#integration_settings_app_id_error").text).to include("App ID must be the app's ID, a number")
    expect(page.at_css("#integration_secret_error").text).to include("Private key must be the app's private key (-----BEGIN RSA PRIVATE KEY-----)")
    save("github_app", settings: { app_id: "1048213", repository: "example-org/infra" }, secret: GithubAppSupport.pem, code: "000000")
    expect(Integration.for("github_app")).not_to be_persisted # a code typed for this save, even within the window an earlier one opened
    save("github_app", settings: { app_id: "1048213", repository: "example-org/infra" }, secret: GithubAppSupport.pem)
    expect(flash[:notice]).to eq("Saved GitHub. Testing it now.")
    integration = Integration.for("github_app")
    expect(integration.credential).to eq(GithubAppSupport.pem)
    expect(AuditEvent.where(action: "integration.changed").last).to have_attributes(target_label: "GitHub", secrets_changed: [ "private_key" ])
    expect(integration.last_check_run).to have_attributes(job_type: "integration_check", parameters: { "integration" => "github_app" })
    get edit_integration_path("github_app")
    expect(response.body).not_to include(GithubAppSupport.pem.lines[1].strip)

    get integrations_path
    expect(row("github_app").values_at(0, 2)).to eq([ "GitHub", "example-org/infra" ])
    integration.last_check_run.update!(state: "succeeded", finished_at: Time.current)
    github_app!(actor: operator)
    get integrations_path
    dump("integrations-github-app")
    expect(row("github_app").last).to eq("Connected")
    expect(page.css(".tn strong").map(&:text)).not_to include("GitHub token")
    get "/settings/integrations/github/edit"
    expect(response).to have_http_status(:not_found)

    get edit_integration_path("github_app")
    dump("integrations-github-app-edit")
    expect(page.at_css("#integration_settings_app_id")["value"]).to eq("1048213")
    expect(page.css("#check_heading + * li, section[aria-labelledby=check_heading] li").map { _1.text.squish }).to include("Installed on example-org and jane-doe")
  end

  # Without the dialog's script (CODE-DIALOG): a credential typed is typed again, and a blank one isn't "keep the saved one".
  it "needs a new code for each save, and asks for the credential again on the page without a script" do
    save
    saved = Integration.for("cloudflare").credential_box
    get edit_integration_path("cloudflare")
    expect_second_factor_form(page.at_css("form[data-second-factor]"), "change Cloudflare", secrets: { "integration[secret]" => "a-new-token-#{'n' * 40}" })
    save(secret: "") # none typed, so the saved one is kept
    expect(Integration.for("cloudflare").credential_box).to eq(saved)
    patch integration_path("cloudflare"), params: { integration: { settings: { zones: "example.net" }, secret: "" }, second_factor_retyped: [ "integration[secret]" ], second_factor_code: totp_code(totp_secret, offset: 1) }
    expect(response).to have_http_status(:forbidden)
    expect(page.text).to include("Type the credential again")

    get edit_integration_path("opnsense")
    expect_second_factor_form(page.at_css("form[data-second-factor]"), "change OPNsense", fill: { "integration[settings][url]" => "https://opnsense.lan" },
                              secrets: { "integration[secret][key]" => "k" * 80, "integration[secret][secret]" => "s" * 80 })
    get edit_integration_path("github_app")
    expect_second_factor_form(page.at_css("form[data-second-factor]"), "change GitHub", fill: { "integration[settings][app_id]" => "1048213" }, secrets: { "integration[secret]" => GithubAppSupport.pem })
    expect(page.at_css("textarea[name='integration[secret]']")).to be_present
  end

  it "has no route for an unknown provider" do
    get "/settings/integrations/aws/edit"
    expect(response).to have_http_status(:not_found)
  end

  it "says for each provider only where it connects, leaving its user and prefixes to its page" do
    saved = { "vsphere" => { "server" => "esxi.example.net", "user" => "console" }, "vsphere_network" => { "server" => "esxi.example.net", "user" => "net" }, "state_bucket" => { "bucket" => "example-state", "prefixes" => %w[tenants/] },
              "backup_bucket" => { "bucket" => "example-backups" }, "vm_access" => { "user" => "ops" }, "fleet_cmdb" => { "url" => "https://fleet.example.net" } }
    saved.each { |provider, settings| Integration.for(provider).update!(settings:, credential_box: "box", credential_set_at: 2.years.ago, last_success_at: Time.utc(2025, 3, 1)) }
    get integrations_path
    expect(saved.keys.to_h { [ _1, row(_1)[2] ] }).to eq("vsphere" => "esxi.example.net", "vsphere_network" => "esxi.example.net", "state_bucket" => "example-state", "backup_bucket" => "example-backups",
                                                         "vm_access" => "SSH", "fleet_cmdb" => "fleet.example.net")
    expect(row("vsphere")[3..4]).to eq([ "1 March 2025", "2 years" ])
    expect(Integrations::Catalog::PROVIDERS.map(&:purpose)).to all(be_present)
    expect(IntegrationsHelper::ICONS.keys).to match_array(Integrations::Catalog.keys)
  end

  it "says why one isn't tested, and of instance access only that its key is ready" do
    opnsense = Integration.for("opnsense").tap { _1.update!(settings: { "url" => "https://firewall.example.net" }, credential_box: "box", credential_set_at: 1.day.ago) }
    status = -> { get(integrations_path) && row("opnsense").last }
    expect(status.call).to eq("Not tested yet")
    run = Run.create!(job_type: "integration_check", parameters: { "integration" => "opnsense" }, state: "failed", failure_reason: "interrupted", finished_at: Time.current, **Run.starter_columns(operator))
    opnsense.update!(last_check_state: "passed", last_checked_at: 1.hour.ago, last_success_at: 1.hour.ago, last_check_run: run)
    expect(status.call).to eq("Not tested Its last test didn't finish")
    opnsense.update!(last_check_run: nil, credential_set_at: Time.current)
    expect(status.call).to eq("Not tested It changed since its last test")
    vm_access!
    get integrations_path
    expect(row("vm_access").values_at(3, 5)).to eq([ "—", "Key is ready" ])
  end

  it "says when one last worked: the time today, yesterday, or the day" do
    travel_to Time.utc(2026, 12, 24, 9, 30)
    sign_in_operator
    { Time.utc(2026, 12, 24, 6, 5) => "Today, 06:05 UTC", Time.utc(2026, 12, 23, 23, 59) => "Yesterday", Time.utc(2026, 12, 1) => "1 December", Time.utc(2025, 12, 31) => "31 December 2025" }.each do |at, words|
      Integration.for("opnsense").update!(settings: { "url" => "https://firewall.example.net" }, last_success_at: at)
      get integrations_path
      expect(row("opnsense")[3]).to eq(words)
    end
  end

  it "reads the list in the same few queries, however many are set up, and marks Settings on each tab" do
    count = lambda do
      seen = 0
      counter = ->(*, payload) { seen += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get integrations_path }
      seen
    end
    count.call
    before = count.call
    Integrations::Catalog.keys.each { |provider| Integration.for(provider).update!(settings: { "server" => "esxi.example.net" }, credential_box: "box", credential_set_at: 1.day.ago) }
    expect(count.call).to be <= before
    [ integrations_path, sizes_path, service_secrets_path ].each do |path|
      get path
      expect(page.at_css("nav[aria-label=Main] [aria-current]").text.squish).to eq("Settings")
    end
  end
end
