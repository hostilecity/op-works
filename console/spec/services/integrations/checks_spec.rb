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

  describe Integrations::Checks::Github do
    let(:provider) { "github" }
    let(:settings) { { "repository" => "hostilecity/op-works" } }
    let(:credential) { "github_pat_#{'a' * 40}" }
    let(:auth) { { "Authorization" => "Bearer #{credential}", "X-GitHub-Api-Version" => "2022-11-28" } }

    def repo(status: 200, headers: { "github-authentication-token-expiration" => "2027-03-01 00:00:00 UTC" }, body: { full_name: "hostilecity/op-works" })
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works").with(headers: auth).to_return(json(body, status:, headers:))
    end

    def writable(*names) = stub_request(:get, %r{/user/repos}).to_return(json(names.map { { full_name: _1, permissions: { push: true } } } + [ { full_name: "rails/rails", permissions: { push: false } } ]))

    it "passes a fine-grained token limited to the repository, recording its expiry" do
      repo
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls?per_page=1&state=all").to_return(json([]))
      writable("hostilecity/op-works")
      expect(results).to eq([ [ true, "The token expires 2027-03-01" ], [ true, "Reads hostilecity/op-works" ], [ true, "Reads its pull requests" ],
                              [ true, "Can write to hostilecity/op-works only" ] ])
      expect(outcome.expires_at).to eq(Time.utc(2027, 3, 1))
      expect(run.log_lines.pluck(:text)).to include("OK: Reads hostilecity/op-works")
    end

    it "fails a token that reaches other repositories or can't read pull requests, and notes one with no expiry" do
      repo(headers: {})
      stub_request(:get, %r{/pulls}).to_return(json({ message: "Resource not accessible by personal access token" }, status: 403))
      writable("hostilecity/op-works", "hostilecity/fleet-cmdb")
      expect(results).to eq([ [ true, "The token has no expiry date" ], [ true, "Reads hostilecity/op-works" ],
                              [ false, "Can't read its pull requests: HTTP 403: Resource not accessible by personal access token (needs pull requests access)" ],
                              [ false, "Can also write to hostilecity/fleet-cmdb: limit the token to hostilecity/op-works (NFR-1)" ] ])
    end

    it "stops at a classic token, a refused token or a repository it can't see" do
      expect(described_class.for(integration, credential: "ghp_classic12345", log:).call.results.sole["text"]).to eq("Not a fine-grained token: use one limited to hostilecity/op-works (NFR-1)")
      repo(status: 401, body: { message: "Bad credentials" })
      expect(results).to eq([ [ false, "GitHub refused the token: HTTP 401: Bad credentials" ] ])
      repo(status: 404, body: { message: "Not Found" })
      expect(results).to eq([ [ false, "The token can't see hostilecity/op-works: HTTP 404: Not Found" ] ])
    end

    it "follows every page of repositories, and fails when there are too many to check (R73-7)" do
      repo
      stub_request(:get, %r{/pulls}).to_return(json([]))
      first = "https://api.github.com/user/repos?per_page=100&affiliation=owner,collaborator,organization_member"
      stub_request(:get, first).to_return(json([ { full_name: "hostilecity/op-works", permissions: { push: true } } ],
                                               headers: { "Link" => '<https://api.github.com/user/repos?page=2>; rel="next"' }))
      stub_request(:get, "https://api.github.com/user/repos?page=2").to_return(json([ { full_name: "hostilecity/other", permissions: { push: true } } ]))
      expect(results.last.last).to eq("Can also write to hostilecity/other: limit the token to hostilecity/op-works (NFR-1)")
      stub_request(:get, "https://api.github.com/user/repos?page=2").to_return(json([], headers: { "Link" => '<https://api.github.com/user/repos?page=2>; rel="next"' }))
      expect(results.last.last).to eq("Couldn't check every repository the token reaches (over 1000): limit it to hostilecity/op-works (NFR-1)")
    end

    it "reports a listing it couldn't make, and an expiry it can't read" do
      repo(headers: { "github-authentication-token-expiration" => "someday" })
      stub_request(:get, %r{/pulls}).to_return(json([]))
      stub_request(:get, %r{/user/repos}).to_return(status: 502, body: "<html>")
      expect(results).to eq([ [ true, "GitHub gave an expiry date that couldn't be read" ], [ true, "Reads hostilecity/op-works" ], [ true, "Reads its pull requests" ],
                              [ false, "Couldn't list the repositories the token reaches: HTTP 502" ] ])
      repo(headers: { "github-authentication-token-expiration" => "2027-13-45 00:00:00 UTC" })
      expect(results.first).to eq([ true, "GitHub gave an expiry date that couldn't be read" ])
    end
  end

  describe Integrations::Checks::Cloudflare do
    let(:provider) { "cloudflare" }
    let(:settings) { { "zones" => %w[homealert.app hostilecity.com] } }
    let(:credential) { "cf-token-#{'b' * 32}" }
    let(:api) { "https://api.cloudflare.com/client/v4" }

    def zones(*names, pages: 1, page: 1) = stub_request(:get, "#{api}/zones?per_page=50&page=#{page}").to_return(json({ result: names.map { { name: _1, id: "id-#{_1}" } }, result_info: { total_pages: pages } }))

    before do
      stub_request(:get, "#{api}/user/tokens/verify").with(headers: { "Authorization" => "Bearer #{credential}" })
        .to_return(json({ success: true, result: { status: "active", expires_on: "2027-06-30T00:00:00Z" } }))
      stub_request(:get, %r{/dns_records}).to_return(json({ result: [] }))
    end

    it "passes a token that sees exactly the projects' zones, over several pages" do
      zones("homealert.app", pages: 2)
      zones("hostilecity.com", pages: 2, page: 2)
      expect(results).to eq([ [ true, "The token is active, until 2027-06-30" ], [ true, "Reads DNS in homealert.app" ], [ true, "Reads DNS in hostilecity.com" ],
                              [ true, "Sees no zone outside homealert.app, hostilecity.com" ] ])
      expect(outcome.expires_at).to eq(Time.utc(2027, 6, 30))
    end

    it "fails a missing zone, a zone without DNS access, and every extra zone" do
      zones("homealert.app", "example.org")
      stub_request(:get, "#{api}/zones/id-homealert.app/dns_records?per_page=1").to_return(json({ errors: [ { message: "Authentication error" } ] }, status: 403))
      expect(results.drop(1)).to eq([ [ false, "Can't read DNS in homealert.app: HTTP 403: Authentication error" ], [ false, "Can't see the zone hostilecity.com" ],
                                      [ false, "Can also see example.org: limit the token to the projects' zones (NFR-1)" ] ])
    end

    it "stops at an inactive token, and at zones it can't list" do
      zones_refused = stub_request(:get, %r{/zones\?}).to_return(json({ errors: [ { message: "Forbidden" } ] }, status: 403))
      expect(results.last).to eq([ false, "Couldn't list zones: HTTP 403: Forbidden" ])
      remove_request_stub(zones_refused)
      stub_request(:get, "#{api}/user/tokens/verify").to_return(json({ success: false, errors: [ { message: "Invalid API Token" } ] }, status: 401))
      expect(results).to eq([ [ false, "Cloudflare refused the token: HTTP 401: Invalid API Token" ] ])
    end
  end

  describe Integrations::Checks::StateBucket do
    let(:provider) { "state_bucket" }
    let(:settings) { { "bucket" => "tf-state-example", "prefix" => "projects/" } }
    let(:rsa) { OpenSSL::PKey::RSA.new(2048) }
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

    it "passes an account that lists only its prefix, signing the token request with the key it never sends" do
      list("projects/", 200, items: [])
      list("", 403, error: { message: "denied" })
      expect(results).to eq([ [ true, "Signed in as state@example.iam.gserviceaccount.com" ], [ true, "Lists state under gs://tf-state-example/projects/" ],
                              [ true, "Refused a listing outside projects/" ] ])
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map(&:body).join).not_to include("PRIVATE KEY")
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
    let(:settings) { { "url" => "https://fleet.lan" } }
    let(:credential) { "fleet-svc-#{'c' * 32}" }

    def answer(status, body = {}) = stub_request(:get, "https://fleet.lan/api/operator/v1/hosts?hostname=console-integration-check.invalid").with(headers: { "Authorization" => "Bearer #{credential}" }).to_return(json(body, status:))

    it "reads hosts through the operator API, and says why when it can't" do
      answer(200, hosts: [])
      expect(results).to eq([ [ true, "Reads hosts through fleet-cmdb's operator API" ] ])
      answer(401, error: { message: "unknown credential" })
      expect(results).to eq([ [ false, "fleet-cmdb refused the credential: HTTP 401: unknown credential" ] ])
      answer(404)
      expect(results.sole.last).to start_with("No operator API at this address")
      answer(500)
      expect(results).to eq([ [ false, "fleet-cmdb answered HTTP 500" ] ])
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
      @logout = soap("Logout")
    end

    it "passes a dedicated account with what Terraform needs and nothing more, escaping what it sends, and signs out" do
      soap("FetchUserPrivilegeOnEntities", body: privileges(*described_class::NEEDED, "System.Read"))
      expect(results).to eq([ [ true, "Reached esxi.lan (VMware ESXi 8.0.3)" ], [ true, "Signed in as svc-console" ],
                              [ true, "Holds the privileges Terraform needs to manage VMs" ], [ true, "Can't change the host's configuration or its permissions" ] ])
      expect(a_request(:post, sdk).with(body: %r{<vim25:password>esxi-pass-&lt;&amp;&gt;-1234</vim25:password>})).to have_been_made
      expect(a_request(:post, sdk).with(body: /FetchUserPrivilegeOnEntities/, headers: { "Cookie" => 'vmware_soap_session="52a1"' })).to have_been_made
      expect(@logout).to have_been_requested
    end

    it "fails missing privileges and admin ones" do
      soap("FetchUserPrivilegeOnEntities", body: privileges("Datastore.AllocateSpace", "Host.Config.Network", "Authorization.ModifyPermissions"))
      expect(results.last(2).map(&:first)).to eq([ false, false ])
      expect(results.last(2).last.last).to eq("Has more access than it needs: Host.Config.Network, Authorization.ModifyPermissions (NFR-1)")
      expect(results[-2].last).to start_with("Lacks privileges Terraform needs: VirtualMachine.Inventory.Create")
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
      expect(Integrations::Http).to receive(:new).with(pin:, beat: anything).and_call_original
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
      let(:known) { [ *described_class::NEEDED, "System.Read", "VirtualMachine.Config.CPUCount", "Host.Config.Network", "Authorization.ModifyPermissions", "Global.Licenses" ] }

      def property(path, body) = stub_request(:post, sdk).with(body: %r{<vim25:RetrievePropertiesEx>.*<vim25:pathSet>#{path}</vim25:pathSet>}).to_return(status: 200, body:, headers: { "Content-Type" => "text/xml" })

      def privilege_list = envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><propSet><name>privilegeList</name><val>#{known.map { "<AuthorizationPrivilege><privId>#{_1}</privId></AuthorizationPrivilege>" }.join}</val></propSet></objects></returnval></RetrievePropertiesExResponse>))

      def answers(*values) = envelope(%(<HasPrivilegeOnEntityResponse xmlns="urn:vim25">#{values.map { "<returnval>#{_1}</returnval>" }.join}</HasPrivilegeOnEntityResponse>))

      before do
        soap("Login", body: envelope(%(<LoginResponse xmlns="urn:vim25"><returnval><key>52a1-session-key</key><userName>svc-console</userName></returnval></LoginResponse>)),
                      headers: { "Set-Cookie" => 'vmware_soap_session="52a1"; Path=/; HttpOnly' })
        soap("FetchUserPrivilegeOnEntities", status: 500, body: fault("The operation is not supported on the object."))
        property("privilegeList", privilege_list)
      end

      it "asks this session about what Terraform needs and each forbidden privilege the host lists" do
        asked = [ *described_class::NEEDED, "Host.Config.Network", "Authorization.ModifyPermissions", "Global.Licenses" ]
        has = soap("HasPrivilegeOnEntity", body: answers(*asked.map { described_class::NEEDED.include?(_1) }))
        expect(results.last(2)).to eq([ [ true, "Holds the privileges Terraform needs to manage VMs" ], [ true, "Can't change the host's configuration or its permissions" ] ])
        expect(has).to have_been_requested
        expect(a_request(:post, sdk).with(body: %r{<vim25:sessionId>52a1-session-key</vim25:sessionId>#{asked.map { "<vim25:privId>#{Regexp.escape(_1)}</vim25:privId>" }.join}})).to have_been_made
        expect(run.log_lines.pluck(:text).join).not_to include("52a1-session-key")
      end

      it "fails what it lacks and what it shouldn't have" do
        soap("HasPrivilegeOnEntity", body: answers(*([ true ] * 6), false, true, false, true))
        expect(results.last(2)).to eq([ [ false, "Lacks privileges Terraform needs: Resource.AssignVMToPool" ],
                                        [ false, "Has more access than it needs: Host.Config.Network, Global.Licenses (NFR-1)" ] ])
      end

      it "reads the account's roles when the host can't answer for a session either" do
        soap("HasPrivilegeOnEntity", status: 500, body: fault("The operation is not supported on the object."))
        soap("RetrieveEntityPermissions", body: envelope(%(<RetrieveEntityPermissionsResponse xmlns="urn:vim25"><returnval><principal>SVC-CONSOLE</principal><roleId>10</roleId></returnval><returnval><principal>root</principal><roleId>-1</roleId></returnval><returnval><principal>EXAMPLE\\svc-console</principal><roleId>11</roleId></returnval></RetrieveEntityPermissionsResponse>)))
        roles = { 10 => described_class::NEEDED.first(4), 11 => described_class::NEEDED.drop(4) + [ "System.Read" ], -1 => [ "Host.Config.Network", "Authorization.ModifyPermissions" ] }
        property("roleList", envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><propSet><name>roleList</name><val>#{roles.map { |id, privs| "<AuthorizationRole><roleId>#{id}</roleId>#{privs.map { "<privilege>#{_1}</privilege>" }.join}</AuthorizationRole>" }.join}</val></propSet></objects></returnval></RetrievePropertiesExResponse>)))
        expect(results.last(2).map(&:first)).to eq([ true, true ]) # root's Admin role isn't this account's
        soap("HasPrivilegeOnEntity", body: answers(true)) # an answer that doesn't match what was asked: the roles decide
        expect(results.last(2).map(&:first)).to eq([ true, true ])
      end

      it "stops at any other error, from either method" do
        soap("HasPrivilegeOnEntity", status: 500, body: fault("NoPermission: Sessions.ValidateSession"))
        expect(results.last).to eq([ false, "The host answered HTTP 500: NoPermission: Sessions.ValidateSession" ])
        soap("FetchUserPrivilegeOnEntities", status: 500, body: fault("A general system error occurred"))
        expect(results.last).to eq([ false, "The host answered HTTP 500: A general system error occurred" ])
      end
    end

    it "still finishes when signing out fails" do
      soap("FetchUserPrivilegeOnEntities", body: privileges(*described_class::NEEDED))
      stub_request(:post, sdk).with(body: /<vim25:Logout>/).to_timeout
      expect(results.map(&:first)).to all(be(true))
    end
  end

  describe "what every test shares" do
    let(:provider) { "fleet_cmdb" }
    let(:settings) { { "url" => "https://fleet.lan" } }
    let(:credential) { "fleet-svc-#{'d' * 32}" }

    it "masks a credential a provider echoes back, in the log and in the results" do
      stub_request(:get, %r{fleet.lan}).to_return(json({ error: { message: "credential #{credential} is revoked" } }, status: 403))
      expect(results).to eq([ [ false, "fleet-cmdb refused the credential: HTTP 403: credential [credential] is revoked" ] ])
      expect(run.log_lines.pluck(:text).join).not_to include(credential)
    end

    it "masks the encoded forms of a credential a provider echoes, in the results too" do
      stub_request(:get, %r{fleet.lan}).to_return(json({ error: { message: "#{CGI.escape(credential)} / #{Base64.strict_encode64(credential)}" } }, status: 403))
      expect(results.sole.last).to eq("fleet-cmdb refused the credential: HTTP 403: [credential] / [credential]")
    end

    it "turns an answer that isn't the JSON or HTTP it expects into a failed result" do
      stub_request(:get, %r{fleet.lan}).to_raise(Net::HTTPBadResponse)
      expect(results).to eq([ [ false, "fleet.lan gave an answer that isn't HTTP" ] ])
      expect(Integrations::Http::Response.new(status: 200, headers: {}, body: "<html>").then { |r| (r.json rescue $!.message) }).to eq("the answer (HTTP 200) wasn't JSON")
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
end
