require "rails_helper"

# Each provider's connection test (P1-INTEGRATIONS, FR-S.5, NFR-1), against stubbed providers: it proves the integration
# works, shows least privilege where the provider can, reports the provider's exact refusal, and never echoes the
# credential.
RSpec.describe Integrations::Check do
  let(:operator) { create(:operator) }
  let(:run) { Run.create!(job_type: "integration_check", parameters: { "integration" => provider }, **Run.starter_columns(operator)) }
  let(:log) { RunLog.new(run, secrets: { "credential" => credential }) }

  def integration = Integration.new(provider:, settings:)

  def outcome = described_class.for(integration, credential:, log:).call

  def results = outcome.results.map { [ _1["ok"], _1["text"] ] }

  def json(body, status: 200, headers: {}) = { status:, body: body.to_json, headers: { "Content-Type" => "application/json" }.merge(headers) }

  describe Integrations::Checks::Cloudflare do
    let(:provider) { "cloudflare" }
    let(:settings) { { "zones" => %w[homealert.app hostilecity.com] } }
    let(:credential) { "cf-token-#{'b' * 32}" }
    let(:api) { "https://api.cloudflare.com/client/v4" }

    let(:access) { "#{api}/accounts/#{account}/access" }

    def zones(*names, pages: 1, page: 1)
      stub_request(:get, "#{api}/zones?per_page=50&page=#{page}")
        .to_return(json({ result: names.map { { name: _1, id: "id-#{_1}", account: { id: account, name: "hostilecity" } } }, result_info: { total_pages: pages } }))
    end

    # The two Access reads (CLOUDFLARE-ACCESS-SERVICE): applications, over pages, and identity providers.
    def access_ok
      stub_request(:get, "#{access}/apps?per_page=50&page=1").to_return(json({ result: [ { domain: "status.example.com" } ], result_info: { total_pages: 2 } }))
      stub_request(:get, "#{access}/apps?per_page=50&page=2").to_return(json({ result: [ { domain: "Wiki.Example.com" }, { domain: nil } ], result_info: { total_pages: 2 } }))
      stub_request(:get, "#{access}/identity_providers?per_page=50&page=1").to_return(json({ result: [ { id: "idp-gh", type: "github" }, { id: "idp-otp", type: "onetimepin" } ] }))
    end

    ACCESS_PASSED = [ [ true, "The zones are in account hostilecity" ], [ true, "Lists Access applications (Access: Apps and Policies › Edit)" ],
                      [ true, "Lists identity providers (Access: Identity Providers › Read): One-time PIN is set up" ] ].freeze

    before do
      stub_request(:get, "#{api}/user/tokens/verify").with(headers: { "Authorization" => "Bearer #{credential}" })
        .to_return(json({ success: true, result: { status: "active", expires_on: "2027-06-30T00:00:00Z" } }))
      stub_request(:get, %r{/dns_records}).to_return(json({ result: [] }))
      access_ok
      # Looked up by name, as modules/vm's cloudflare_zone data source does (VM-DNS-ZONE).
      stub_request(:get, %r{/zones\?name=}).to_return { |request| json({ result: [ { name: (name = request.uri.query_values["name"]), id: "id-#{name}" } ] }) }
      # CLOUDFLARE-TUNNEL-SERVICE: each zone's account, and that account's tunnels.
      stub_request(:get, %r{/zones/id-[a-z.]+\z}).to_return(json({ result: { account: { id: account } } }))
      stub_request(:get, "#{api}/accounts/#{account}/cfd_tunnel?per_page=1&is_deleted=false").to_return(json({ result: [] }))
    end

    let(:account) { "fedcba9876543210fedcba9876543210" }

    it "passes a token that sees exactly the projects' zones, over several pages, and records each zone it reads DNS in" do
      zones("homealert.app", pages: 2)
      zones("hostilecity.com", pages: 2, page: 2)
      expect(results).to eq([ [ true, "The token is active, until 2027-06-30" ], [ true, "Reads DNS in homealert.app" ], [ true, "Reads DNS in hostilecity.com" ],
                              [ true, "Sees no zone outside homealert.app, hostilecity.com" ], *ACCESS_PASSED, [ true, "Lists Cloudflare Tunnels in the zones' account" ] ])
      expect(outcome.expires_at).to eq(Time.utc(2027, 6, 30))
      expect(outcome.results.filter_map { _1["access_account"] }).to eq([ { "id" => account, "name" => "hostilecity" } ])
      expect(outcome.results.filter_map { _1["access_apps"] }).to eq([ { "domains" => "status.example.com,wiki.example.com" } ])
      expect(outcome.results.filter_map { _1["access_login"] }).to eq([ { "onetimepin" => "yes" } ])
      expect(outcome.results.filter_map { _1["zone"] }).to eq([ { "name" => "homealert.app", "id" => "id-homealert.app" }, { "name" => "hostilecity.com", "id" => "id-hostilecity.com" } ])
      expect(outcome.results.filter_map { _1["account"] }).to eq([ { "id" => account } ])
      expect(a_request(:get, "#{api}/zones?name=hostilecity.com").with(headers: { "Authorization" => "Bearer #{credential}" })).to have_been_made.at_least_once
    end

    it "records which zones have a wildcard record, in the read that proves it reads DNS there (HOSTNAME-FIELD)" do
      zones("homealert.app", "hostilecity.com")
      wildcard = stub_request(:get, "#{api}/zones/id-homealert.app/dns_records?name=*.homealert.app").to_return(json({ result: [ { name: "*.homealert.app", type: "CNAME" } ] }))
      stub_request(:get, "#{api}/zones/id-hostilecity.com/dns_records?name=*.hostilecity.com").to_return(json({ result: [ { name: "*.hostilecity.com", type: "MX" }, { name: "a.hostilecity.com", type: "A" } ] }))
      expect(outcome.results.filter_map { _1["zone"] }.to_h { _1.values_at("name", "wildcard") }).to eq("homealert.app" => "yes", "hostilecity.com" => nil)
      expect(wildcard).to have_been_requested.once
      expect(a_request(:get, %r{/dns_records\?name=})).to have_been_made.twice
    end

    it "records the hostnames a tunnel serves, for Add route, and nothing when it can't read them all (TUNNEL-ROUTE-TAKEOVER)" do
      zones("homealert.app", "hostilecity.com")
      target = "11111111-2222-3333-4444-555555555555.cfargotunnel.com"
      listed = ->(zone, body, **more) { stub_request(:get, "#{api}/zones/id-#{zone}/dns_records?per_page=1000&proxied=true&type=CNAME").to_return(json(body, **more)) }
      listed.("homealert.app", { result: [ { name: "app.homealert.app", content: target, proxied: true }, { name: "x.homealert.app", content: "example.net", proxied: true }, { name: "y.homealert.app", content: target, proxied: false } ], result_info: { total_pages: 1 } })
      listed.("hostilecity.com", { result: [ { name: "a.hostilecity.com", content: target, proxied: true } ], result_info: { total_pages: 2 } })
      expect(outcome.results.filter_map { _1["zone"] }.to_h { _1.values_at("name", "tunneled") }).to eq("homealert.app" => { "app.homealert.app" => target }, "hostilecity.com" => nil)
      listed.("homealert.app", { errors: [] }, status: 403)
      again = described_class.for(integration, credential:, log:).call
      expect(again.results.filter_map { _1["zone"] }.map { _1["tunneled"] }).to eq([ nil, nil ])
    end

    it "fails a zone it can't look up by name: the token lacks Zone Read, which every plan needs" do
      zones("homealert.app", "hostilecity.com")
      stub_request(:get, "#{api}/zones?name=homealert.app").to_return(json({ errors: [ { message: "Forbidden" } ] }, status: 403))
      stub_request(:get, "#{api}/zones?name=hostilecity.com").to_return(json({ result: [] }))
      expect(results.drop(1)).to eq([ [ false, "Can't look zone homealert.app up by name: give the token Zone Read" ],
                                      [ false, "Can't look zone hostilecity.com up by name: give the token Zone Read" ],
                                      [ true, "Sees no zone outside homealert.app, hostilecity.com" ], *ACCESS_PASSED, [ true, "Lists Cloudflare Tunnels in the zones' account" ] ])
      expect(outcome.results.filter_map { _1["zone"] }).to be_empty
    end

    it "fails a missing zone, a zone without DNS access, and every extra zone" do
      zones("homealert.app", "example.org")
      stub_request(:get, "#{api}/zones/id-homealert.app/dns_records?name=*.homealert.app").to_return(json({ errors: [ { message: "Authentication error" } ] }, status: 403))
      expect(results.drop(1)).to eq([ [ false, "Can't read DNS in homealert.app: HTTP 403: Authentication error" ], [ false, "Can't see the zone hostilecity.com" ],
                                      [ false, "Can also see example.org: limit the token to the instances' zones (NFR-1)" ], *ACCESS_PASSED, [ true, "Lists Cloudflare Tunnels in the zones' account" ] ])
    end

    it "fails each Access read the token lacks apart, as optional, naming the permission, so the integration still passes for DNS; no One-time PIN is a fact" do
      zones("homealert.app", "hostilecity.com")
      stub_request(:get, %r{/access/apps}).to_return(json({ errors: [ { message: "Authentication error" } ] }, status: 403))
      stub_request(:get, %r{/access/identity_providers}).to_return(status: 403, body: "<html>no</html>")
      found = outcome
      access_reads = found.results.select { _1["text"].include?("for Cloudflare Access") }
      expect(access_reads.map { [ _1["ok"], _1["text"] ] }).to eq([
        [ false, "Optional: can't list Access applications (HTTP 403: Authentication error): give the token Access: Apps and Policies › Edit, for Cloudflare Access" ],
        [ false, "Optional: can't list identity providers (HTTP 403): give the token Access: Identity Providers › Read (or, if Cloudflare refuses that for this list, " \
                 "Access: Organizations, Identity Providers, and Groups › Read), for Cloudflare Access" ]
      ])
      expect(access_reads.map { _1["optional"] }).to eq([ true, true ])
      expect(Integration.passed?(found.results)).to be(true) # Request instance keeps its zones
      stub_request(:get, %r{/access/apps}).to_return(json({ result: [] }))
      stub_request(:get, %r{/access/identity_providers}).to_return(json({ result: [ { id: "idp-gh", type: "github" } ] }))
      expect(results).to include([ true, "Lists identity providers (Access: Identity Providers › Read): no One-time PIN login method" ])
      expect(outcome.results.filter_map { _1["access_login"] }).to eq([ { "onetimepin" => "no" } ])
    end

    it "reads nothing for Cloudflare Access when no zone names its account" do
      stub_request(:get, "#{api}/zones?per_page=50&page=1").to_return(json({ result: [ { name: "homealert.app", id: "id-homealert.app" } ] }))
      expect(results.map(&:last).grep(/Access|account hostilecity/)).to be_empty
    end

    # CLOUDFLARE-TUNNEL-SERVICE (ADR 0003's amendment): Account, Cloudflare Tunnel, Edit on the zones' one account. Optional:
    # a token without it still passes, so Request instance keeps its zones; only Cloudflare Tunnel is refused.
    it "passes a token that can't list the zones' account's tunnels, zones in two accounts, or none it can see, saying Cloudflare Tunnel can't be used" do
      zones("homealert.app", "hostilecity.com")
      stub_request(:get, "#{api}/accounts/#{account}/cfd_tunnel?per_page=1&is_deleted=false").to_return(json({ errors: [ { message: "Authentication error" } ] }, status: 403))
      found = outcome
      expect(found.results.last).to include("ok" => false, "optional" => true,
                                             "text" => "Optional: can't list Cloudflare Tunnels in the zones' account: HTTP 403: Authentication error: give the token Account, Cloudflare Tunnel, Edit, for Cloudflare Tunnel")
      expect(Integration.passed?(found.results)).to be(true)
      expect(found.results.filter_map { _1["zone"] }.size).to eq(2) # Request instance's zones are kept
      expect(found.results.filter_map { _1["account"] }).to be_empty
      expect(run.log_lines.pluck(:text)).to include("NOT AVAILABLE: Optional: can't list Cloudflare Tunnels in the zones' account: HTTP 403: Authentication error: give the token Account, Cloudflare Tunnel, Edit, for Cloudflare Tunnel")

      stub_request(:get, "#{api}/zones/id-hostilecity.com").to_return(json({ result: { account: { id: "0" * 32 } } }))
      expect(results.last).to eq([ false, "Optional: can't tell which one account the zones are in: Cloudflare Tunnel needs it" ])
      stub_request(:get, %r{/zones/id-[a-z.]+\z}).to_return(json({ errors: [] }, status: 403))
      expect(Integration.passed?(outcome.results)).to be(true)
      expect(Integration.passed?([ { "ok" => false, "optional" => true } ] + [ { "ok" => false } ])).to be(false)

      zones("example.org")
      expect(results.last).to eq([ false, "Can also see example.org: limit the token to the instances' zones (NFR-1)" ]) # no zone of its own: no account to ask
    end

    it "names an Access permission only when Cloudflare refused the read, each read apart" do
      zones("homealert.app", "hostilecity.com")
      kinds = { %r{/access/apps} => "Access applications", %r{/access/identity_providers} => "identity providers" }
      kinds.each do |url, what|
        read = -> { outcome.tap { |found| expect(Integration.passed?(found.results)).to be(true) }.results.select { _1["text"].include?(what) }.sole }
        [ [ 429, "Rate limited" ], [ 500, nil ], [ 503, "Unavailable" ] ].each do |status, message|
          stub_request(:get, url).to_return(json({ errors: [ { message: } ] }, status:))
          expect(read.()).to include("ok" => false, "optional" => true, "text" => "Optional: couldn't list #{what}: #{[ "HTTP #{status}", message ].compact.join(': ')}: test again")
        end
        stub_request(:get, url).to_return(status: 502, body: "<html>Bad gateway</html>")
        expect(read.()["text"]).to eq("Optional: couldn't list #{what}: HTTP 502: test again")
        [ 401, 403 ].each do |status|
          stub_request(:get, url).to_return(json({ errors: [ { message: "No" } ] }, status:))
          expect(read.()["text"]).to start_with("Optional: can't list #{what} (HTTP #{status}: No): give the token Access: ")
        end
        stub_request(:get, url).to_return(json({ result: [] }))
      end
    end

    it "says nothing of the token's permission, or of the zones' accounts, when Cloudflare only didn't answer" do
      zones("homealert.app", "hostilecity.com")
      tunnels = "#{api}/accounts/#{account}/cfd_tunnel?per_page=1&is_deleted=false"
      [ [ 429, "Rate limited" ], [ 500, nil ], [ 503, "Unavailable" ] ].each do |status, message|
        stub_request(:get, tunnels).to_return(json({ errors: [ { message: } ] }, status:))
        found = outcome
        expect(found.results.last).to include("ok" => false, "optional" => true, "text" => "Optional: couldn't list Cloudflare Tunnels: #{[ "HTTP #{status}", message ].compact.join(': ')}: test again")
        expect(Integration.passed?(found.results)).to be(true)
      end
      stub_request(:get, tunnels).to_return(status: 502, body: "<html>Bad gateway</html>")
      expect(results.last).to eq([ false, "Optional: couldn't list Cloudflare Tunnels: HTTP 502: test again" ])
      stub_request(:get, tunnels).to_return(json({ errors: [ { message: "Bad token" } ] }, status: 401)) # that is a refusal
      expect(results.last.last).to start_with("Optional: can't list Cloudflare Tunnels in the zones' account: HTTP 401: Bad token: give the token")

      stub_request(:get, tunnels).to_return(json({ result: [] }))
      stub_request(:get, %r{/zones/id-[a-z.]+\z}).to_return(json({ errors: [ { message: "Unavailable" } ] }, status: 503))
      expect(results.last).to eq([ false, "Optional: couldn't list Cloudflare Tunnels: HTTP 503: Unavailable: test again" ])
      # One that did answer is enough to tell the account by, as before.
      stub_request(:get, "#{api}/zones/id-homealert.app").to_return(json({ result: { account: { id: account } } }))
      expect(results.last).to eq([ true, "Lists Cloudflare Tunnels in the zones' account" ])
    end

    it "stops at an inactive token, and at zones it can't list" do
      zones_refused = stub_request(:get, %r{/zones\?}).to_return(json({ errors: [ { message: "Forbidden" } ] }, status: 403))
      expect(results.last).to eq([ false, "Couldn't list zones: HTTP 403: Forbidden: give the token Zone Read" ])
      remove_request_stub(zones_refused)
      stub_request(:get, "#{api}/user/tokens/verify").to_return(json({ success: false, errors: [ { message: "Invalid API Token" } ] }, status: 401))
      expect(results).to eq([ [ false, "Cloudflare refused the token: HTTP 401: Invalid API Token" ] ])
    end
  end

  describe Integrations::Checks::BackupBucket do
    let(:provider) { "backup_bucket" }
    let(:settings) { { "bucket" => "op-works-backups" } }
    let(:credential) { BackupBundle.credential }
    let(:log) { RunLog.new(run, secrets: described_class.secrets(credential, "bundle")) }
    let(:api) { "https://storage.googleapis.com/storage/v1/b/op-works-backups/o" }
    let(:object) { "pgdump/daily/_check/20261207T120000Z.txt" }
    let(:object_url) { "#{api}/#{ERB::Util.url_encode(object)}" }

    def token(role) = "ya29.#{role}-token-EXAMPLE"

    def bearer(role) = { "Authorization" => "Bearer #{token(role)}" }

    def list(role, prefix, status) = stub_request(:get, "#{api}?#{URI.encode_www_form(prefix:, maxResults: 1, fields: 'items(name)')}").with(headers: bearer(role)).to_return(json({ error: { message: "nope" } }, status:))

    def object_call(method, role, status, media: false) = stub_request(method, "#{object_url}#{'?alt=media' if media}").with(headers: bearer(role)).to_return(json({ error: { message: "denied" } }, status:))

    before do
      travel_to Time.utc(2026, 12, 7, 12)
      stub_request(:post, "https://oauth2.googleapis.com/token").to_return do |request|
        input = URI.decode_www_form(request.body).to_h.fetch("assertion").split(".")[1]
        role = JSON.parse(Base64.urlsafe_decode64(input))["iss"].split("@").first
        json({ access_token: token(role) })
      end
      stub_request(:post, "https://storage.googleapis.com/upload/storage/v1/b/op-works-backups/o?#{URI.encode_www_form(uploadType: 'media', name: object)}")
        .with(headers: bearer("writer"), body: "op-works check\n").to_return(json({ name: object }))
      object_call(:get, "writer", 403, media: true)
      object_call(:delete, "writer", 403)
      list("reader", "pgdump/", 200)
      object_call(:get, "reader", 200, media: true)
      object_call(:delete, "reader", 403)
      list("pgbackrest", "pgbackrest/", 200)
      list("pgbackrest", "pgdump/", 403)
    end

    after { travel_back }

    it "proves each key does what it is for and no more, and shows the age recipient" do
      expect(results.map(&:first)).to all(be(true))
      texts = results.map(&:last)
      expect(texts.first).to match(/\AThe age identity's recipient, which the instances encrypt pg_dump backups to: age1[0-9a-z]{58}\z/)
      expect(texts.drop(1)).to eq([ "The writer key signs in as writer@example.iam.gserviceaccount.com", "The reader key signs in as reader@example.iam.gserviceaccount.com",
                                    "The pgbackrest key signs in as pgbackrest@example.iam.gserviceaccount.com", "The writer uploads under pgdump/ (#{object})",
                                    "The writer is refused: can't read a backup", "The writer is refused: can't delete a backup", "The reader lists pgdump/",
                                    "The reader reads the writer's upload", "The reader is refused: can't delete a backup", "pgBackRest's key lists pgbackrest/",
                                    "pgBackRest's key is refused: can't list pgdump/" ])
    end

    it "fails keys with more access than they need, or that can't do their job" do
      object_call(:get, "writer", 200, media: true)
      object_call(:delete, "reader", 204)
      list("pgbackrest", "pgdump/", 500)
      list("reader", "pgdump/", 403)
      object_call(:get, "reader", 404, media: true)
      list("pgbackrest", "pgbackrest/", 403)
      failures = results.reject(&:first).map(&:last)
      expect(failures).to eq([ "The writer can read a backup: take that permission away (NFR-1)", "The reader can't list pgdump/: HTTP 403: nope",
                               "The reader can't read #{object}: HTTP 404: denied", "The reader can delete a backup: take that permission away (NFR-1)",
                               "pgBackRest's key can't list pgbackrest/: HTTP 403: nope", "pgBackRest's key trying to list pgdump/ gave HTTP 500: nope, not a refusal" ])
    end

    it "stops when the writer can't upload, a key's token address isn't Google's, the bundle or the identity can't be read" do
      stub_request(:post, %r{/upload/}).to_return(json({ error: { message: "writer lacks storage.objects.create" } }, status: 403))
      expect(results.last).to eq([ false, "The writer can't upload under pgdump/: HTTP 403: writer lacks storage.objects.create" ])
      elsewhere = described_class.for(integration, credential: BackupBundle.credential(reader: BackupBundle.key("reader").merge("token_uri" => "https://attacker.example/token")), log:)
      expect(elsewhere.call.results.last["text"]).to eq("The reader key's token address isn't Google's: refusing to sign a request for it")
      broken = described_class.for(integration, credential: "{}", log:)
      expect(broken.call.results.sole["text"]).to eq("The bundle must be JSON with writer, pgbackrest, reader, age_identity")
      allow(Integrations::BackupBucket).to receive(:recipient).and_raise(Integrations::BackupBucket::Unreadable, "age-keygen isn't installed on this worker")
      expect(results.sole).to eq([ false, "The age identity can't be used: age-keygen isn't installed on this worker" ])
    end
  end

  describe Integrations::Checks::StateBucket do
    let(:provider) { "state_bucket" }
    let(:settings) { { "bucket" => "tf-state-example", "prefix" => "projects/" } }
    let(:rsa) { BackupBundle.rsa("state") }
    let(:key) { { type: "service_account", private_key_id: "0123456789abcdef0123456789abcdef01234567", private_key: rsa.to_pem, client_email: "state@example.iam.gserviceaccount.com", token_uri: "https://oauth2.googleapis.com/token" } }
    let(:credential) { key.to_json }
    let(:log) { RunLog.new(run, secrets: described_class.secrets(credential, "service_account_key")) }
    let(:listing) { "https://storage.googleapis.com/storage/v1/b/tf-state-example/o" }

    before do
      stub_request(:post, "https://oauth2.googleapis.com/token").with { |request|
        assertion = URI.decode_www_form(request.body).to_h.fetch("assertion")
        input, signature = assertion.rpartition(".").values_at(0, 2)
        claims = JSON.parse(Base64.urlsafe_decode64(input.split(".").last))
        rsa.public_key.verify(OpenSSL::Digest.new("SHA256"), Base64.urlsafe_decode64(signature), input) &&
          claims.values_at("iss", "aud", "scope") == [ key[:client_email], key[:token_uri], described_class::SCOPE ]
      }.to_return(json({ access_token: "ya29.EXAMPLE-token" }))
    end

    it "masks the access token it obtains (R73-10)" do
      list("projects/", 403, error: { message: "token ya29.EXAMPLE-token can't list" })
      expect(results.last.last).to end_with("HTTP 403: token [google_access_token] can't list")
    end

    def list(prefix, status, body = {}) = stub_request(:get, "#{listing}?#{URI.encode_www_form(prefix:, maxResults: 1, fields: 'items(name)')}").with(headers: { "Authorization" => "Bearer ya29.EXAMPLE-token" }).to_return(json(body, status:))

    # The probe objects (review of #246): uploaded under a prefix as <prefix>_console-check/probe-<hex>, then deleted.
    def probe(prefix, made: 200, gone: 204, body: {})
      upload = stub_request(:post, %r{\Ahttps://storage\.googleapis\.com/upload/storage/v1/b/tf-state-example/o\?name=#{Regexp.escape(prefix)}_console-check/probe-\h{12}&uploadType=media\z})
                 .with(headers: { "Authorization" => "Bearer ya29.EXAMPLE-token" }).to_return(json(body, status: made))
      delete = stub_request(:delete, %r{\A#{Regexp.escape(listing)}/#{Regexp.escape(prefix.delete_suffix('/'))}(?:%2F|/)_console-check(?:%2F|/)probe-\h{12}\z})
                 .with(headers: { "Authorization" => "Bearer ya29.EXAMPLE-token" }).to_return(json(body, status: gone))
      [ upload, delete ]
    end

    before { %w[projects/ tenants/].each { probe(_1) } }

    it "passes an account that lists only its prefix, signing the token request with the key it never sends" do
      list("projects/", 200, items: [])
      list("", 403, error: { message: "denied" })
      expect(results).to eq([ [ true, "Signed in as state@example.iam.gserviceaccount.com" ], [ true, "Lists state under gs://tf-state-example/projects/" ],
                              [ true, "Writes and deletes state under gs://tf-state-example/projects/" ], [ true, "Refused a listing outside projects/" ] ])
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map(&:body).join).not_to include("PRIVATE KEY")
    end

    # TENANT-CREATE: a list of prefixes, projects/ for legacy state and tenants/ for new tenants', each listed, and refused
    # outside them all. One that can't list tenants/ stops the check.
    context "with both prefixes" do
      let(:settings) { { "bucket" => "tf-state-example", "prefixes" => %w[projects/ tenants/] } }

      it "lists under each prefix and is refused outside them all" do
        list("projects/", 200, items: [])
        list("tenants/", 200, items: [])
        list("", 403, error: { message: "denied" })
        upload, delete = probe("tenants/")
        expect(results).to eq([ [ true, "Signed in as state@example.iam.gserviceaccount.com" ], [ true, "Lists state under gs://tf-state-example/projects/" ],
                                [ true, "Writes and deletes state under gs://tf-state-example/projects/" ], [ true, "Lists state under gs://tf-state-example/tenants/" ],
                                [ true, "Writes and deletes state under gs://tf-state-example/tenants/" ], [ true, "Refused a listing outside projects/ and tenants/" ] ])
        expect([ upload, delete ]).to all(have_been_requested.once)
        list("", 200)
        expect(results.last).to eq([ false, "Can also list outside projects/ and tenants/: limit the account to those prefixes (NFR-1)" ])
        list("tenants/", 403, error: { message: "state@ lacks storage.objects.list" })
        expect(results.last).to eq([ false, "Can't list gs://tf-state-example/tenants/: HTTP 403: state@ lacks storage.objects.list" ])
      end

      # Review of #246: a missing write or delete on tenants/ shows here, before a tenant's first apply finds it.
      it "stops when it can't write a probe under a prefix, or can't delete the one it wrote" do
        list("projects/", 200, items: [])
        list("tenants/", 200, items: [])
        list("", 403, error: { message: "denied" })
        probe("tenants/", made: 403, body: { error: { message: "state@ lacks storage.objects.create" } })
        expect(results.last).to eq([ false, "Can't write under gs://tf-state-example/tenants/: HTTP 403: state@ lacks storage.objects.create" ])
        probe("tenants/", gone: 403, body: { error: { message: "state@ lacks storage.objects.delete" } })
        expect(results.last).to match([ false, %r{\AWrote gs://tf-state-example/tenants/_console-check/probe-\h{12} but can't delete it: HTTP 403: state@ lacks storage.objects.delete\. Delete it by hand, and let the account delete under tenants/\z} ])
      end
    end

    it "fails an account that can list outside its prefix, or gets an odd answer there" do
      list("projects/", 200)
      list("", 200)
      expect(results.last).to eq([ false, "Can also list outside projects/: limit the account to the prefix (NFR-1)" ])
      list("", 500, error: { message: "backend" })
      expect(results.last).to eq([ false, "The listing outside projects/ gave HTTP 500: backend, not a refusal" ])
    end

    it "stops when the prefix can't be listed, the key is refused or unreadable, or its token address isn't Google's" do
      list("projects/", 403, error: { message: "state@ lacks storage.objects.list" })
      expect(results.last).to eq([ false, "Can't list gs://tf-state-example/projects/: HTTP 403: state@ lacks storage.objects.list" ])
      stub_request(:post, "https://oauth2.googleapis.com/token").to_return(json({ error_description: "Invalid JWT Signature." }, status: 400))
      expect(results).to eq([ [ false, "Google refused the key: HTTP 400: Invalid JWT Signature." ] ])
      broken = described_class.for(integration, credential: key.merge(private_key: "-----BEGIN PRIVATE KEY-----\nbroken\n-----END PRIVATE KEY-----").to_json, log:)
      expect(broken.call.results.sole["text"]).to eq("The key file's private key couldn't be read")
      elsewhere = described_class.for(integration, credential: key.merge(token_uri: "https://attacker.example/token").to_json, log:)
      expect(elsewhere.call.results.sole["text"]).to eq("The key's token address isn't Google's: refusing to sign a request for it")
    end

    it "gives the log the key's id and private key lines to mask, since the file's short lines can't be" do
      secrets = described_class.secrets(credential, "service_account_key")
      expect(secrets.keys).to eq(%w[service_account_key_id service_account_key])
      expect(RunLog::Masker.new(secrets).call(rsa.to_pem.lines[1].strip)).to eq("[service_account_key]")
    end
  end

  describe Integrations::Checks::FleetCmdb do
    let(:provider) { "fleet_cmdb" }
    let(:settings) { { "url" => "https://fleet.lan", "dashboard_url" => "https://fleet.example.com" } }
    let(:credential) { "fleet-svc-#{'c' * 32}" }
    let(:api) { "https://fleet.lan/api/operator/v1" }
    let(:no_host) { Integrations::Checks::FleetCmdb::NO_HOST }

    def answer(status, body = {}) = stub_request(:get, "#{api}/hosts?hostname=console-integration-check.invalid").with(headers: { "Authorization" => "Bearer #{credential}" }).to_return(json(body, status:))

    # How fleet-cmdb answers each write probe: 403 without the scope, the body's or the lookup's refusal with it.
    def scopes(preregister: 400, retire: 404, reenroll: 404)
      stub_request(:post, "#{api}/hosts").with(body: "{}", headers: { "Authorization" => "Bearer #{credential}" }).to_return(json({ error: { code: "x" } }, status: preregister))
      stub_request(:post, "#{api}/hosts/#{no_host}/retire").with(body: { hostname: "console-integration-check.invalid" }.to_json).to_return(json({}, status: retire))
      stub_request(:post, "#{api}/hosts/#{no_host}/reenroll").with(body: "{}").to_return(json({}, status: reenroll))
    end

    before { scopes }

    # hosts:reenroll is required since the owner accepted it for rebuilds (ADR 0015 as amended, 2026-12-21).
    it "reads hosts and holds the scopes the console uses, hosts:reenroll among them, writing nothing (ADR 0015)" do
      answer(200, hosts: [])
      expect(results).to eq([ [ true, "Reads hosts through fleet-cmdb's operator API" ],
                              [ true, "Holds hosts:preregister, hosts:retire, and hosts:reenroll, to pre-register, retire and re-enroll its own hosts" ] ])
      new_one = "fleet-cmdb fixes a credential's scopes when it is created, so create a new one there with hosts:read, hosts:preregister, hosts:retire and hosts:reenroll; " \
                "the hosts the console pre-registered with the old one are then retired there by hand"
      scopes(preregister: 422, retire: 403, reenroll: 404)
      expect(results.drop(1)).to eq([ [ false, "The credential lacks hosts:retire. #{new_one}" ] ])
      scopes(reenroll: 403)
      expect(results.drop(1)).to eq([ [ false, "The credential lacks hosts:reenroll (a rebuilt instance's fleet agent keeps its host with it). #{new_one}" ] ])
      scopes(preregister: 500)
      expect(results.last).to eq([ false, "fleet-cmdb answered HTTP 500 when the test checked hosts:preregister" ])
    end

    it "stops before sending anything to the public dashboard name, as the integration saved it (review R107-S4)" do
      settings["dashboard_url"] = "https://fleet.lan"
      expect(results).to eq([ [ false, "The API address is fleet-cmdb's public dashboard name: use its private agent hostname" ] ])
      expect(a_request(:any, %r{fleet.lan})).not_to have_been_made
    end

    it "fails, saying so, while the public dashboard address isn't saved: settings from before the field (review R107-N3)" do
      settings.delete("dashboard_url")
      answer(200, hosts: [])
      expect(results.first).to eq([ false, "Not guarded: #{Integrations::FleetCmdb::UNGUARDED}. Until then the fleet agent can't be installed" ])
      expect(results.drop(1).map(&:first)).to all(be(true))
    end

    it "stops at the read, and says why when it can't" do
      answer(401, error: { message: "unknown credential" })
      expect(results).to eq([ [ false, "fleet-cmdb refused the credential: HTTP 401: unknown credential" ] ])
      answer(403, error: { message: "This credential does not have the scope this endpoint needs." })
      expect(results).to eq([ [ false, "The credential lacks hosts:read: HTTP 403: This credential does not have the scope this endpoint needs." ] ])
      answer(404)
      expect(results.sole.last).to start_with("No operator API at this address")
      answer(500)
      expect(results).to eq([ [ false, "fleet-cmdb answered HTTP 500" ] ])
      expect(a_request(:post, %r{fleet.lan})).not_to have_been_made
    end

    it "accepts an origin certificate the console doesn't trust only by its pinned fingerprint" do
      pin = ([ "CD" ] * 32).join(":")
      expect(Integrations::Http).to receive(:new).with(pin:, pinnable: true, beat: anything).and_call_original
      allow_any_instance_of(Integrations::Http).to receive(:check_pin) # proved against a real TLS server in http_spec.rb
      answer(200, hosts: [])
      outcome = described_class.for(Integration.new(provider:, settings: settings.merge("certificate_sha256" => pin)), credential:, log:).call
      expect(outcome.results.first["text"]).to eq("Reads hosts through fleet-cmdb's operator API, its certificate the pinned one")
    end

    it "gives an untrusted host's fingerprint to pin" do
      stub_request(:get, %r{fleet.lan}).to_raise(OpenSSL::SSL::SSLError.new("certificate verify failed (unable to get local issuer certificate)"))
      allow(Integrations::Http).to receive_messages(peer_certificate: :cert, fingerprint: ([ "EF" ] * 32).join(":"))
      expect(results.sole.last).to eq("fleet.lan's certificate isn't trusted (unable to get local issuer certificate); its SHA-256 fingerprint is #{([ 'EF' ] * 32).join(':')}: pin it if that is your host's")
    end
  end

  describe Integrations::Checks::Vsphere do
    let(:provider) { "vsphere" }
    let(:settings) { { "server" => "esxi.lan", "user" => "svc-console", "certificate_sha256" => nil } }
    let(:credential) { "esxi-pass-<&>-1234" }
    let(:sdk) { "https://esxi.lan/sdk" }

    def envelope(body) = %(<?xml version="1.0"?><soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/"><soapenv:Body>#{body}</soapenv:Body></soapenv:Envelope>)

    def content = envelope(%(<RetrieveServiceContentResponse xmlns="urn:vim25"><returnval><rootFolder type="Folder">ha-folder-root</rootFolder><about><fullName>VMware ESXi 8.0.3</fullName></about><sessionManager type="SessionManager">ha-sessionmgr</sessionManager><authorizationManager type="AuthorizationManager">ha-authmgr</authorizationManager><propertyCollector type="PropertyCollector">ha-property-collector</propertyCollector></returnval></RetrieveServiceContentResponse>))

    def privileges(*names) = envelope(%(<FetchUserPrivilegeOnEntitiesResponse xmlns="urn:vim25"><returnval><entity type="Folder">ha-folder-root</entity>#{names.map { "<privileges>#{_1}</privileges>" }.join}</returnval></FetchUserPrivilegeOnEntitiesResponse>))

    def fault(text) = envelope("<soapenv:Fault><faultcode>ServerFaultCode</faultcode><faultstring>#{text}</faultstring></soapenv:Fault>")

    def soap(action, status: 200, body: envelope(""), headers: {})
      stub_request(:post, sdk).with(body: /<vim25:#{action}>/).to_return(status:, body:, headers: { "Content-Type" => "text/xml" }.merge(headers))
    end

    before do
      soap("RetrieveServiceContent", body: content)
      soap("Login", body: envelope("<LoginResponse/>"), headers: { "Set-Cookie" => 'vmware_soap_session="52a1"; Path=/; HttpOnly' })
      soap("FindByInventoryPath", body: envelope(%(<FindByInventoryPathResponse xmlns="urn:vim25"/>))) # no instance to ask about, unless an example has one
      @logout = soap("Logout")
    end

    # Whether it may take a volume off an instance is a result of its own, always the last: its examples are below.
    def results = super.reject { _1.last.include?("take a volume off an instance") }

    it "passes a dedicated account with what Terraform needs and nothing more, escaping what it sends, and signs out" do
      soap("FetchUserPrivilegeOnEntities", body: privileges(*described_class::NEEDED, *described_class::VOLUMES.keys, "System.Read"))
      expect(results).to eq([ [ true, "Reached esxi.lan (VMware ESXi 8.0.3)" ], [ true, "Signed in as svc-console" ],
                              [ true, "Holds the privileges the console needs to manage instances" ], [ true, "Holds what volumes need: Datastore > Browse datastore, Datastore > Low level file operations, and Virtual machine > Interaction > Power off" ],
                              [ true, "Can't change the host's configuration or its permissions" ] ])
      expect(a_request(:post, sdk).with(body: %r{<vim25:password>esxi-pass-&lt;&amp;&gt;-1234</vim25:password>})).to have_been_made
      expect(a_request(:post, sdk).with(body: /FetchUserPrivilegeOnEntities/, headers: { "Cookie" => 'vmware_soap_session="52a1"' })).to have_been_made
      expect(@logout).to have_been_requested
    end

    it "fails missing privileges and admin ones" do
      soap("FetchUserPrivilegeOnEntities", body: privileges("Datastore.AllocateSpace", "Host.Config.Network", "Authorization.ModifyPermissions"))
      expect(results.last(2).map(&:first)).to eq([ false, false ])
      expect(results.last(2).last.last).to eq("Has more access than it needs: Host.Config.Network, Authorization.ModifyPermissions (NFR-1)")
      expect(results[-3].last).to start_with("Lacks privileges Terraform needs: VirtualMachine.Inventory.Create")
    end

    it "names what volumes need when the account lacks it (VOLUME-DISKS; owner, 2026-12-20)" do
      soap("FetchUserPrivilegeOnEntities", body: privileges(*described_class::NEEDED, "VirtualMachine.Interact.PowerOff"))
      expect(results[-2]).to eq([ false, "Lacks what volumes need: Datastore > Browse datastore (Datastore.Browse), Datastore > Low level file operations (Datastore.FileManagement). " \
                                         "New volumes, Grow and an unattached volume's size need them" ])
    end

    it "stops at root, a refused sign-in, an error answer, and an untrusted certificate, and says when one is accepted as set" do
      expect(described_class.for(Integration.new(provider:, settings: settings.merge("user" => "Root")), credential:, log:).call.results.last["text"])
        .to start_with("Signs in as root")
      soap("Login", status: 500, body: fault("Cannot complete login due to an incorrect user name or password."))
      expect(results.last).to eq([ false, "The host refused the sign-in: HTTP 500: Cannot complete login due to an incorrect user name or password." ])
      expect(@logout).not_to have_been_requested
      soap("RetrieveServiceContent", status: 503, body: "busy")
      expect(results).to eq([ [ false, "The host answered HTTP 503" ] ])
      stub_request(:post, sdk).to_raise(OpenSSL::SSL::SSLError.new("SSL_connect returned=1 errno=0 state=error: certificate verify failed (self-signed certificate)"))
      expect(results).to eq([ [ false, "esxi.lan's certificate isn't trusted (self-signed certificate)" ] ])
    end

    it "accepts a self-signed host only by its pinned certificate (R73-5)" do
      pin = ([ "AB" ] * 32).join(":")
      expect(Integrations::Http).to receive(:new).with(pin:, pinnable: true, beat: anything).and_call_original
      allow_any_instance_of(Integrations::Http).to receive(:check_pin) # proved against a real TLS server in http_spec.rb
      soap("FetchUserPrivilegeOnEntities", body: privileges(*described_class::NEEDED))
      outcome = described_class.for(Integration.new(provider:, settings: settings.merge("certificate_sha256" => pin)), credential:, log:).call
      expect(outcome.results.first["text"]).to eq("Reached esxi.lan (VMware ESXi 8.0.3), its certificate the pinned one")
    end

    it "masks the session cookie it is given (R73-10)" do
      soap("Login", body: envelope("<LoginResponse/>"), headers: { "Set-Cookie" => 'vmware_soap_session="session-cookie-52a1"; Path=/' })
      soap("FetchUserPrivilegeOnEntities", status: 500, body: fault("session session-cookie-52a1 has no privileges"))
      expect(results.last).to eq([ false, "The host answered HTTP 500: session [vsphere_session] has no privileges" ])
    end

    describe "on a standalone ESXi host, which doesn't support FetchUserPrivilegeOnEntities (ESXi 7.0.3, 2026-12-05)" do
      let(:known) { [ *described_class::NEEDED, "System.Read", "VirtualMachine.Config.CPUCount", "Host.Config.Network", "Authorization.ModifyPermissions", "Global.Licenses", "Host.Config.Firmware" ] }

      def property(path, body) = stub_request(:post, sdk).with(body: %r{<vim25:RetrievePropertiesEx>.*<vim25:pathSet>#{path}</vim25:pathSet>}).to_return(status: 200, body:, headers: { "Content-Type" => "text/xml" })

      def privilege_list = envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><propSet><name>privilegeList</name><val>#{known.map { "<AuthorizationPrivilege><privId>#{_1}</privId></AuthorizationPrivilege>" }.join}</val></propSet></objects></returnval></RetrievePropertiesExResponse>))

      def answers(*values) = envelope(%(<HasPrivilegeOnEntityResponse xmlns="urn:vim25">#{values.map { "<returnval>#{_1}</returnval>" }.join}</HasPrivilegeOnEntityResponse>))

      before do
        soap("Login", body: envelope(%(<LoginResponse xmlns="urn:vim25"><returnval><key>52a1-session-key</key><userName>svc-console</userName></returnval></LoginResponse>)),
                      headers: { "Set-Cookie" => 'vmware_soap_session="52a1"; Path=/; HttpOnly' })
        soap("FetchUserPrivilegeOnEntities", status: 500, body: fault("The operation is not supported on the object."))
        property("privilegeList", privilege_list)
      end

      def roles(granted) = property("roleList", envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><propSet><name>roleList</name><val>#{granted.map { |id, privs| "<AuthorizationRole><roleId>#{id}</roleId>#{privs.map { "<privilege>#{_1}</privilege>" }.join}</AuthorizationRole>" }.join}</val></propSet></objects></returnval></RetrievePropertiesExResponse>)))

      def permissions(*granted) = soap("RetrieveEntityPermissions", body: envelope(%(<RetrieveEntityPermissionsResponse xmlns="urn:vim25">#{granted.map { |principal, role, group = false| "<returnval><principal>#{principal}</principal><group>#{group}</group><roleId>#{role}</roleId></returnval>" }.join}</RetrieveEntityPermissionsResponse>)))

      let(:asked) { [ *described_class::NEEDED, *described_class::VOLUMES.keys, described_class::REMOVE_DISK, *described_class::KNOWN_FORBIDDEN, "Host.Config.Firmware" ] }

      it "asks this session about what Terraform needs, the forbidden privileges every host has, and those this one lists" do
        has = soap("HasPrivilegeOnEntity", body: answers(*asked.map { (described_class::NEEDED + described_class::VOLUMES.keys).include?(_1) }))
        expect(results.last(4)).to eq([ [ true, "Read this session's privileges on the host's root folder (it doesn't support FetchUserPrivilegeOnEntities)" ],
                                        [ true, "Holds the privileges the console needs to manage instances" ], [ true, "Holds what volumes need: Datastore > Browse datastore, Datastore > Low level file operations, and Virtual machine > Interaction > Power off" ],
                                        [ true, "Can't change the host's configuration or its permissions" ] ])
        expect(has).to have_been_requested
        expect(a_request(:post, sdk).with(body: %r{<vim25:sessionId>52a1-session-key</vim25:sessionId>#{asked.map { "<vim25:privId>#{Regexp.escape(_1)}</vim25:privId>" }.join}})).to have_been_made
        expect(run.log_lines.pluck(:text).join).not_to include("52a1-session-key")
      end

      it "fails what it lacks and what it shouldn't have" do
        held = [ *described_class::NEEDED.first(6), *described_class::VOLUMES.keys, "Host.Config.Network", "Global.Licenses" ]
        soap("HasPrivilegeOnEntity", body: answers(*asked.map { held.include?(_1) }))
        expect(results.last(3)).to eq([ [ false, "Lacks privileges Terraform needs: Resource.AssignVMToPool, VirtualMachine.Interact.Reset" ], [ true, "Holds what volumes need: Datastore > Browse datastore, Datastore > Low level file operations, and Virtual machine > Interaction > Power off" ],
                                        [ false, "Has more access than it needs: Host.Config.Network, Global.Licenses (NFR-1)" ] ])
      end

      it "stops when the host's list of privileges is empty, or its answer doesn't match what was asked (R98-2, R98-5)" do
        property("privilegeList", envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"/>)))
        expect(results.last).to eq([ false, "Couldn't read the host's list of privileges, so what this account must not have can't be checked" ])
        property("privilegeList", privilege_list)
        soap("HasPrivilegeOnEntity", body: answers(true))
        expect(results.last).to eq([ false, "The host answered for 1 of the #{asked.size} privileges asked about" ])
      end

      describe "when the host can't answer for a session either, or won't for this account (R98-4)" do
        before { soap("HasPrivilegeOnEntity", status: 500, body: fault("The operation is not supported on the object.")) }

        it "reads the roles granted to this account directly, in any form of its name (R98-3)" do
          permissions([ "SVC-CONSOLE", 10 ], [ "root", -1 ], [ "EXAMPLE\\svc-console", 11 ], [ "svc-console@example", 11 ], [ "svc-consoles", -1 ])
          roles(10 => described_class::NEEDED.first(4), 11 => described_class::NEEDED.drop(4) + described_class::VOLUMES.keys + [ "System.Read" ], -1 => [ "Host.Config.Network", "Authorization.ModifyPermissions" ])
          expect(results.last(4)).to eq([ [ true, "Read the roles granted to svc-console directly on the host's root folder (it can't answer for a session)" ],
                                          [ true, "Holds the privileges the console needs to manage instances" ], [ true, "Holds what volumes need: Datastore > Browse datastore, Datastore > Low level file operations, and Virtual machine > Interaction > Power off" ],
                                          [ true, "Can't change the host's configuration or its permissions" ] ])
          settings["user"] = "OTHER\\svc-console" # another domain's account of the same name isn't this one
          expect(results.last(2).map(&:first)).to eq([ false, true ])
          soap("HasPrivilegeOnEntity", status: 500, body: fault("NoPermission: Sessions.ValidateSession"))
          settings["user"] = "svc-console@EXAMPLE"
          expect(results.last(2).map(&:first)).to eq([ true, true ])
        end

        it "fails a group that grants forbidden privileges, since membership can't be checked (R98-1)" do
          permissions([ "svc-console", 10 ], [ "Administrators", -1, true ], [ "Readers", 12, true ])
          roles(10 => described_class::NEEDED + described_class::VOLUMES.keys, 12 => [ "System.Read" ], -1 => [ "Host.Config.Network", "Host.Config.Storage", "Authorization.ModifyPermissions", "Global.Licenses" ])
          expect(results).to include([ false, "Groups on the host have more access than this account should, and membership can't be checked here: " \
                                              "Administrators (Host.Config.Network, Host.Config.Storage, Authorization.ModifyPermissions, …). " \
                                              "Grant the console's role to the account directly, and keep it out of those groups (NFR-1)" ])
          expect(results.last(2).map(&:first)).to eq([ true, true ])
        end

        it "takes a direct No Access to mean nothing is held (R98-6)" do
          permissions([ "svc-console", 10 ], [ "svc-console", -5 ])
          roles(10 => described_class::NEEDED)
          expect(results.last(3).map(&:first)).to eq([ false, false, true ])
          expect(results[-3]).to eq([ false, "Lacks privileges Terraform needs: #{described_class::NEEDED.join(', ')}" ])
        end
      end

      # VOLUME-DELETE-ATTACHED: which way of asking works on this host, and what it says. It never fails the test: only Detach
      # needs it.
      describe "whether it may take a volume off an instance" do
        let(:needed) { [ *described_class::NEEDED, *described_class::VOLUMES.keys ] }
        let(:remove) { described_class::REMOVE_DISK }

        def outcome = described_class.for(integration, credential:, log:).call.results

        def told = outcome.last.then { [ _1["ok"], _1["optional"], _1["remove_disk"], _1["text"] ] }

        def instance!(*ids, name: nil)
          folder = envelope(%(<FindByInventoryPathResponse xmlns="urn:vim25"><returnval type="Folder">ha-folder-vm</returnval></FindByInventoryPathResponse>))
          stub_request(:post, sdk).with(body: %r{<vim25:inventoryPath>ha-datacenter/vm</vim25:inventoryPath>}).to_return(status: 200, body: folder)
          stub_request(:post, sdk).with(body: %r{<vim25:inventoryPath>ha-datacenter/vm/#{name}</vim25:inventoryPath>}).to_return(status: 200, body: folder.sub('"Folder">ha-folder-vm', '"VirtualMachine">42')) if name
          property("childEntity", envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><propSet><name>childEntity</name><val><ManagedObjectReference type="Folder">9</ManagedObjectReference><ManagedObjectReference type="VirtualMachine">42</ManagedObjectReference></val></propSet></objects></returnval></RetrievePropertiesExResponse>)))
          property("effectiveRole", envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><propSet><name>effectiveRole</name><val>#{ids.map { "<int>#{_1}</int>" }.join}</val></propSet></objects></returnval></RetrievePropertiesExResponse>)))
        end

        def session!(*held) = soap("HasPrivilegeOnEntity", body: answers(*asked.map { held.include?(_1) }))

        before { soap("HasPrivilegeOnEntity", status: 500, body: fault("The operation is not supported on the object.")) }

        it "reads this session's own role on an instance first, as on the owner's host, a group's role included" do
          permissions([ "svc-console", 10 ], [ "Operators", 11, true ])
          roles(10 => needed, 11 => [ remove, "System.View" ])
          instance!(10, 11)
          expect(told).to eq([ true, nil, { "held" => "yes", "way" => "instance" },
                               "Can take a volume off an instance: holds Virtual machine > Change Configuration > Remove disk (#{remove}), as this session's own role on an instance says" ])
          expect(a_request(:post, sdk).with(body: %r{<vim25:type>VirtualMachine</vim25:type><vim25:pathSet>effectiveRole</vim25:pathSet>.*<vim25:obj type="VirtualMachine">42</vim25:obj>}m)).to have_been_made
          instance!(10)
          expect(told).to eq([ false, true, { "held" => "no", "way" => "instance" }, "Can't take a volume off an instance: lacks Virtual machine > Change Configuration > Remove disk (#{remove}), " \
                                                                                     "as this session's own role on an instance says. Only Detach needs it" ])
          expect(Integration.passed?(outcome)).to be(true)
        end

        it "goes by how the rest was read when an instance's role says nothing it can trust: none, one the host doesn't list, or less than the account has" do
          permissions([ "svc-console", 10 ])
          roles(10 => [ *needed, remove ], 12 => [ "System.View" ])
          [ [], [ 10, 99 ], [ 12 ] ].each do |ids|
            instance!(*ids)
            expect(told).to eq([ true, nil, { "held" => "yes", "way" => "roles" }, "Can take a volume off an instance: holds Virtual machine > Change Configuration > Remove disk (#{remove}), " \
                                                                                   "as the roles granted to the account on the host say" ]), ids.inspect
          end
          session!(*needed)
          expect(told[2]).to eq("held" => "no", "way" => "session")
          soap("FetchUserPrivilegeOnEntities", body: privileges(*needed, remove))
          expect(told[2]).to eq("held" => "yes", "way" => "account")
        end

        it "says it can't tell when an instance's role and the session's answer differ on it" do
          roles(10 => [ *needed, remove ], 11 => needed)
          words = "Couldn't tell whether it can take a volume off an instance (#{remove}): this session's own role on an instance and this session's privileges on the host say different things"
          session!(*needed)
          instance!(10)
          expect(told).to eq([ false, true, { "held" => "unknown", "way" => "instance" }, words ])
          session!(*needed, remove)
          instance!(11)
          expect(told).to eq([ false, true, { "held" => "unknown", "way" => "instance" }, words ])
          instance!(10)
          expect(told[2]).to eq("held" => "yes", "way" => "instance")
        end

        it "says it can't tell when only a group has it" do
          permissions([ "svc-console", 10 ], [ "Operators", 11, true ])
          roles(10 => needed, 11 => [ remove ])
          expect(told).to eq([ false, true, { "held" => "unknown", "way" => "roles" }, "Couldn't tell whether it can take a volume off an instance (#{remove}): a group on the host has that privilege, " \
                                                                                       "and whether the account is in it can't be read" ])
          permissions([ "svc-console", 10 ])
          expect(told[2]).to eq("held" => "no", "way" => "roles")
        end

        it "never fails the test when the host won't answer the new question" do
          session!(*needed, remove)
          instance!(10)
          property("roleList", "").to_return(status: 500, body: fault("NoPermission"))
          expect([ Integration.passed?(outcome), told[2] ]).to eq([ true, { "held" => "yes", "way" => "session" } ])
          [ "effectiveRole", "childEntity" ].each do |path|
            property(path, "").to_return(status: 500, body: fault("NoPermission"))
            expect([ Integration.passed?(outcome), told[2] ]).to eq([ true, { "held" => "yes", "way" => "session" } ]), path
          end
          stub_request(:post, sdk).with(body: /<vim25:FindByInventoryPath>/).to_timeout
          expect([ Integration.passed?(outcome), told[2] ]).to eq([ true, { "held" => "yes", "way" => "session" } ])
        end

        it "is asked again before a Detach, the way the Test saw work, on that very instance; anything else is no answer" do
          check = -> { described_class.for(integration, credential:, log:) }
          roles(10 => [ *needed, remove ], 11 => needed)
          instance!(10, name: "db-1")
          expect(check.().remove_disk?("instance", "db-1")).to be(true)
          expect(a_request(:post, sdk).with(body: %r{ha-datacenter/vm/db-1<})).to have_been_made
          instance!(11, name: "db-1")
          expect(check.().remove_disk?("instance", "db-1")).to be(false)
          soap("FindByInventoryPath", body: envelope(%(<FindByInventoryPathResponse xmlns="urn:vim25"/>)))
          expect(check.().remove_disk?("instance", "db-1")).to be_nil
          session!(*needed, remove)
          expect(check.().remove_disk?("session", "db-1")).to be(true)
          session!(*needed)
          expect([ check.().remove_disk?("session", "db-1"), check.().remove_disk?("roles", "db-1") ]).to eq([ false, nil ]) # it isn't read from the roles now
          soap("Login", status: 500, body: fault("no"))
          expect(check.().remove_disk?("session", "db-1")).to be_nil
          stub_request(:post, sdk).to_timeout
          expect(check.().remove_disk?("session", "db-1")).to be_nil
        end

        it "isn't asked of the networking account" do
          expect(Integrations::Checks::VsphereNetwork::REMOVE_DISK).to be_nil
        end
      end

      it "stops at any other error, from either method" do
        soap("HasPrivilegeOnEntity", status: 500, body: fault("A general system error occurred"))
        expect(results.last).to eq([ false, "The host answered HTTP 500: A general system error occurred" ])
        soap("FetchUserPrivilegeOnEntities", status: 500, body: fault("A general system error occurred"))
        expect(results.last).to eq([ false, "The host answered HTTP 500: A general system error occurred" ])
      end
    end

    it "still finishes when signing out fails" do
      soap("FetchUserPrivilegeOnEntities", body: privileges(*described_class::NEEDED, *described_class::VOLUMES.keys))
      stub_request(:post, sdk).with(body: /<vim25:Logout>/).to_timeout
      expect(results.map(&:first)).to all(be(true))
    end
  end

  describe Integrations::Checks::VsphereNetwork do
    let(:provider) { "vsphere_network" }
    let(:settings) { { "server" => "esxi.lan", "user" => "op-works-net", "certificate_sha256" => nil } }
    let(:credential) { "net-pass-1234" }
    let(:sdk) { "https://esxi.lan/sdk" }

    def envelope(body) = %(<?xml version="1.0"?><soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/"><soapenv:Body>#{body}</soapenv:Body></soapenv:Envelope>)

    def soap(action, body: envelope(""), headers: {})
      stub_request(:post, sdk).with(body: /<vim25:#{action}>/).to_return(status: 200, body:, headers: { "Content-Type" => "text/xml" }.merge(headers))
    end

    def privileges(*names) = envelope(%(<FetchUserPrivilegeOnEntitiesResponse xmlns="urn:vim25"><returnval><entity type="Folder">ha-folder-root</entity>#{names.map { "<privileges>#{_1}</privileges>" }.join}</returnval></FetchUserPrivilegeOnEntitiesResponse>))

    before do
      soap("RetrieveServiceContent", body: envelope(%(<RetrieveServiceContentResponse xmlns="urn:vim25"><returnval><rootFolder type="Folder">ha-folder-root</rootFolder><sessionManager type="SessionManager">ha-sessionmgr</sessionManager><authorizationManager type="AuthorizationManager">ha-authmgr</authorizationManager></returnval></RetrieveServiceContentResponse>)))
      soap("Login", body: envelope("<LoginResponse/>"), headers: { "Set-Cookie" => 'vmware_soap_session="52a1"; Path=/; HttpOnly' })
      soap("Logout")
    end

    it "passes op-works-net with Host.Config.Network alone, the other way round from the VM account (ADR 0021)" do
      soap("FetchUserPrivilegeOnEntities", body: privileges("Host.Config.Network", "System.Read"))
      expect(results.last(2)).to eq([ [ true, "Holds Host.Config.Network, which tenants' port groups need" ], [ true, "Can't manage instances, change other host configuration or change permissions" ] ])
    end

    it "fails anything beyond it, named in no list: an allowlist" do
      soap("FetchUserPrivilegeOnEntities", body: privileges("Host.Config.Network", "Host.Config.NetService", "Host.Local.ManageUserGroups", "Datastore.Browse", "System.View"))
      expect(results.last).to eq([ false, "Has more access than it needs: Host.Config.NetService, Host.Local.ManageUserGroups, Datastore.Browse (NFR-1)" ])
    end

    it "on a standalone host, asks about the network privilege as needed and its own forbidden list (HasPrivilegeOnEntity)" do
      stub_request(:post, sdk).with(body: /<vim25:Login>/).to_return(status: 200, headers: { "Content-Type" => "text/xml", "Set-Cookie" => 'vmware_soap_session="52a1"; Path=/' },
                                                                    body: envelope(%(<LoginResponse xmlns="urn:vim25"><returnval><key>52a1-key</key></returnval></LoginResponse>)))
      stub_request(:post, sdk).with(body: /<vim25:FetchUserPrivilegeOnEntities>/).to_return(status: 500, headers: { "Content-Type" => "text/xml" },
                                                                                            body: envelope("<soapenv:Fault><faultcode>ServerFaultCode</faultcode><faultstring>The operation is not supported on the object.</faultstring></soapenv:Fault>"))
      listed = %w[Host.Config.Network Host.Config.Firmware System.Read]
      stub_request(:post, sdk).with(body: %r{<vim25:RetrievePropertiesEx>.*<vim25:pathSet>privilegeList</vim25:pathSet>}).to_return(status: 200, headers: { "Content-Type" => "text/xml" },
        body: envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><propSet><name>privilegeList</name><val>#{listed.map { "<AuthorizationPrivilege><privId>#{_1}</privId></AuthorizationPrivilege>" }.join}</val></propSet></objects></returnval></RetrievePropertiesExResponse>)))
      asked = [ *described_class::NEEDED, *described_class::KNOWN_FORBIDDEN, "Host.Config.Firmware" ]
      has = soap("HasPrivilegeOnEntity", body: envelope(%(<HasPrivilegeOnEntityResponse xmlns="urn:vim25">#{asked.map { "<returnval>#{_1 == 'Host.Config.Network'}</returnval>" }.join}</HasPrivilegeOnEntityResponse>)))
      expect(results.last(2)).to eq([ [ true, "Holds Host.Config.Network, which tenants' port groups need" ], [ true, "Can't manage instances, change other host configuration or change permissions" ] ])
      expect(a_request(:post, sdk).with(body: %r{#{asked.map { "<vim25:privId>#{Regexp.escape(_1)}</vim25:privId>" }.join}})).to have_been_made
      expect(has).to have_been_requested
    end

    it "fails an account that lacks it, or can also manage VMs or other host configuration" do
      soap("FetchUserPrivilegeOnEntities", body: privileges("Host.Config.Storage", "VirtualMachine.Inventory.Create", "System.Read"))
      expect(results.last(2)).to eq([ [ false, "Lacks privileges Terraform needs: Host.Config.Network" ],
                                      [ false, "Has more access than it needs: Host.Config.Storage, VirtualMachine.Inventory.Create (NFR-1)" ] ])
    end
  end

  describe "what every test shares" do
    let(:provider) { "fleet_cmdb" }
    let(:settings) { { "url" => "https://fleet.lan", "dashboard_url" => "https://fleet.example.com" } }
    let(:credential) { "fleet-svc-#{'d' * 32}" }

    it "masks a credential a provider echoes back, in the log and in the results" do
      stub_request(:get, %r{fleet.lan}).to_return(json({ error: { message: "credential #{credential} is revoked" } }, status: 403))
      expect(results).to eq([ [ false, "The credential lacks hosts:read: HTTP 403: credential [credential] is revoked" ] ])
      expect(run.log_lines.pluck(:text).join).not_to include(credential)
    end

    it "masks the encoded forms of a credential a provider echoes, in the results too" do
      stub_request(:get, %r{fleet.lan}).to_return(json({ error: { message: "#{CGI.escape(credential)} / #{Base64.strict_encode64(credential)}" } }, status: 403))
      expect(results.sole.last).to eq("The credential lacks hosts:read: HTTP 403: [credential] / [credential]")
    end

    it "turns an answer that isn't the JSON or HTTP it expects into a failed result" do
      stub_request(:get, %r{fleet.lan}).to_raise(Net::HTTPBadResponse)
      expect(results).to eq([ [ false, "fleet.lan gave an answer that isn't HTTP" ] ])
      expect(Integrations::Http::Response.new(status: 200, headers: {}, body: "<html>").then { |r| (r.json rescue $!.message) }).to eq("the answer (HTTP 200) wasn't JSON")
    end

    it "marks only a failure to get an answer as one" do
      flags = -> { Integrations::Check.for(integration, credential:, log:).call.results.map { _1["unreachable"] } }
      stub_request(:get, %r{fleet.lan}).to_timeout
      expect(flags.call).to eq([ true ])
      stub_request(:get, %r{fleet.lan}).to_return(status: 403, body: "{}")
      expect(flags.call.compact).to eq([])
    end

    it "turns an unreachable host into a result" do
      stub_request(:get, %r{fleet.lan}).to_timeout
      expect(results).to eq([ [ false, "fleet.lan didn't answer within 10 seconds" ] ])
      stub_request(:get, %r{fleet.lan}).to_raise(SocketError)
      expect(results).to eq([ [ false, "couldn't reach fleet.lan (SocketError)" ] ])
      stub_request(:get, %r{fleet.lan}).to_raise(OpenSSL::SSL::SSLError.new("wrong version number"))
      expect(results).to eq([ [ false, "TLS failed with fleet.lan" ] ])
      stub_request(:get, %r{fleet.lan}).to_return(status: 200, body: "x" * (Integrations::Http::MAX_BODY + 1))
      expect(results.sole.last).to start_with("the answer was longer than")
    end

    it "never sends a credential over plain http, and needs each provider to say what it checks" do
      expect { Integrations::Http.new.get("http://fleet.lan/") }.to raise_error(Integrations::Http::Unreachable, /plain http/)
      expect { described_class.new(integration, credential:, log:).call }.to raise_error(NotImplementedError)
    end
  end

  describe Integrations::Checks::Opnsense do
    let(:provider) { "opnsense" }
    let(:settings) { { "url" => "https://opnsense.lan" } }
    let(:credential) { "#{'k' * 20}:#{'s' * 40}" }
    let(:auth) { { "Authorization" => "Basic #{Base64.strict_encode64(credential)}" } }
    let(:log) { RunLog.new(run, secrets: described_class.secrets(credential, "api_key")) }

    def answer(path, status, body = {}) = stub_request(:get, "https://opnsense.lan#{path}").with(headers: auth).to_return(json(body, status:))

    def firewall(filter: 200, nat: 200, alias_edit: 405, system: 403, firmware: 403)
      answer("/api/firewall/filter/search_rule", filter, rows: [])
      answer("/api/firewall/d_nat/search_rule", nat, rows: [])
      answer("/api/firewall/alias/set_item", alias_edit)
      answer("/api/core/system/status", system)
      answer("/api/core/firmware/status", firmware)
    end

    it "passes a key that reaches the firewall and nothing else, with GETs only, writing nothing" do
      firewall
      expect(results).to eq([ [ true, "Reads firewall rules and port forwards, and may edit aliases" ], [ true, "Refused the system and firmware APIs" ] ])
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map(&:method).uniq).to eq([ :get ])
    end

    it "names OPNsense's privileges a key lacks, read-only aliases included, and one that reaches too far (R128-4)" do
      firewall(nat: 403, alias_edit: 403, firmware: 200)
      expect(results).to eq([ [ false, "The key's user can't reach port forwards and aliases (edit): give it #{described_class::PRIVILEGES}" ],
                              [ false, "The key can also read firmware: limit its user to #{described_class::PRIVILEGES} (NFR-1)" ] ])
      firewall(system: 404)
      expect(results.last).to eq([ false, "Couldn't tell whether the key reaches system status: OPNsense answered HTTP 404" ]) # R128-5
    end

    it "stops on a refused key, a wrong address, an OPNsense before 26.1, or an odd answer (R128-2)" do
      firewall(filter: 401)
      expect(results).to eq([ [ false, "OPNsense refused the key: check the key and secret, and that the user is enabled" ] ])
      firewall(filter: 404)
      expect(results).to eq([ [ false, "No firewall rules API at this address: is it OPNsense's web address?" ] ])
      firewall(nat: 404)
      expect(results).to eq([ [ false, "This OPNsense has no destination NAT API: port forwards need OPNsense 26.1 or later (OQ-8)" ] ])
      firewall(filter: 500)
      expect(results.last).to eq([ false, "OPNsense answered HTTP 500 for firewall rules" ])
    end

    it "masks the credential, each half, and its basic-auth form (R128-6)" do
      expect(described_class.secrets(credential, "api_key")).to eq("api_key" => credential, "api_key_key" => "k" * 20, "api_key_secret" => "s" * 40,
                                                                    "api_key_basic" => Base64.strict_encode64(credential))
    end
  end

  describe Integrations::Checks::VmAccess do
    let(:provider) { "vm_access" }
    let(:settings) { { "user" => "engineer" } }
    let(:dir) { Pathname(Dir.mktmpdir) }
    let(:credential) { "not read by these examples" }

    after { FileUtils.rm_rf(dir) }

    def key(type, bits: nil, passphrase: "")
      path = dir.join("#{type}#{bits}")
      system("ssh-keygen", "-q", "-t", type, *([ "-b", bits.to_s ] if bits), "-N", passphrase, "-C", "test", "-f", path.to_s, exception: true)
      path.read
    end

    it "passes an unencrypted Ed25519 key and shows its public key for the VMs, never the private one" do
      private_key = key("ed25519")
      public_key = Integrations::Checks::VmAccess.public_key(private_key)
      outcome = described_class.for(integration, credential: private_key, log: RunLog.new(run, secrets: Integrations::Checks::VmAccess.secrets(private_key, "private_key"))).call
      expect(outcome.results.map { [ _1["ok"], _1["text"] ] }).to eq([ [ true, "An unencrypted Ed25519 key, for the user engineer" ],
                                                                       [ true, "Its public key, #{Integrations::InstanceAccess.fingerprint(public_key)}: #{public_key.split.first(2).join(' ')} homelab-console-worker" ] ])
      expect(run.log_lines.pluck(:text).join).not_to include(private_key.lines[1].strip)
    end

    it "refuses an encrypted key, a weak RSA key and a type it doesn't accept, and passes strong RSA" do
      [ [ key("ed25519", passphrase: "a passphrase here"), "ssh-keygen can't read the key without a passphrase: save an unencrypted OpenSSH private key" ],
        [ key("rsa", bits: 2048), "A 2048-bit RSA key is too weak: use Ed25519, or RSA of 3072 bits or more" ],
        [ key("rsa", bits: 3072), "An unencrypted RSA key, for the user engineer" ] ].each do |private_key, text|
        expect(described_class.for(integration, credential: private_key, log:).call.results.first["text"]).to eq(text)
      end
      { "ssh-dss AAAAB3 old" => "ssh-dss keys aren't accepted: use Ed25519", "ssh-ed25519 AAAAB3 old" => "ssh-keygen gave no Ed25519 public key: save the key again",
        "ssh-ed25519 not/base64! old" => "ssh-keygen gave no Ed25519 public key: save the key again", "ssh-ed25519 AAA= old" => "ssh-keygen gave no Ed25519 public key: save the key again",
        "ssh-rsa #{[ [ 7, "ssh-rsa" ].pack("Na*") ].pack("m0")}" => "A 0-bit RSA key is too weak: use Ed25519, or RSA of 3072 bits or more" }.each do |public_key, text|
        allow(Integrations::Checks::VmAccess).to receive(:public_key).and_return(public_key)
        expect(described_class.for(integration, credential:, log:).call.results.map { [ _1["ok"], _1["text"] ] }).to eq([ [ false, text ] ])
      end
    end

    it "takes the key from ssh-keygen's output alone, never a warning before it" do
      private_key = key("ed25519")
      bin = dir.join("bin").tap(&:mkpath)
      bin.join("ssh-keygen").write("#!/bin/sh\necho 'Warning: something' >&2\nexec #{`which ssh-keygen`.strip} \"$@\"\n")
      bin.join("ssh-keygen").chmod(0o755)
      path = ENV.fetch("PATH")
      ENV["PATH"] = "#{bin}:#{path}"
      expect(described_class.public_key(private_key)).to match(/\Assh-ed25519 AAAA\S+/)
    ensure
      ENV["PATH"] = path
    end

    describe "its key's lines in the log" do
      it "masks each line of the key body" do
        credential = key("ed25519")
        masked = Integrations::Checks::VmAccess.secrets(credential, "private_key").fetch("private_key")
        expect(masked).not_to include("-----BEGIN")
        expect(masked.lines.map(&:strip)).to eq(credential.lines.map(&:strip).reject { _1.start_with?("-----") }.select { _1.length >= RunLog::Masker::MIN_LENGTH })
      end
    end
  end
end
