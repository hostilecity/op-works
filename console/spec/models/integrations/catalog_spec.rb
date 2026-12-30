require "rails_helper"

# What Settings accepts for each provider (P1-INTEGRATIONS): closed shapes, never free text.
RSpec.describe Integrations::Catalog do
  def clean(key, raw) = described_class.clean(described_class.fetch(key), raw)

  it "cleans each provider's settings, and refuses what doesn't fit" do
    expect(clean("vsphere", { "server" => " ESXi.lan:443 ", "user" => "svc-console", "certificate_sha256" => "ab" * 32 }))
      .to eq([ { "server" => "esxi.lan:443", "user" => "svc-console", "certificate_sha256" => ([ "AB" ] * 32).join(":") }, {} ])
    expect(clean("vsphere", { "server" => "esxi.lan", "user" => "u", "certificate_sha256" => " " })).to eq([ { "server" => "esxi.lan", "user" => "u", "certificate_sha256" => nil }, {} ])
    expect(clean("vsphere", { "server" => "esxi.lan", "user" => "u", "certificate_sha256" => "AB:CD" }).last).to eq("certificate_sha256" => "must be a SHA-256 fingerprint: 64 hexadecimal digits")
    expect(clean("cloudflare", "x").last).to eq("settings" => "must be a set of named values")
    expect(clean("vsphere", { "server" => "esxi.lan; rm", "user" => "a b" }).last)
      .to eq("server" => "must be a host name, optionally with :port", "user" => "must be a user name: letters, digits and . _ @ \\ -")
    expect(clean("cloudflare", ActionController::Parameters.new(zones: "Homealert.app, hostilecity.com hostilecity.com")))
      .to eq([ { "zones" => %w[homealert.app hostilecity.com] }, {} ])
    expect(clean("cloudflare", { "zones" => "bad_zone, x" }).last).to eq("zones" => "bad_zone, x are not domains")
    expect(clean("cloudflare", { "zones" => "nope" }).last).to eq("zones" => "nope is not a domain")
    expect(clean("cloudflare", { "zones" => " , " }).last).to eq("zones" => "can't be blank")
    # The state bucket's prefixes (TENANT-CREATE): a list, each a path ending in /, none inside another.
    expect(clean("state_bucket", { "bucket" => "tf-state", "prefixes" => "tenants/, projects/ projects/" })).to eq([ { "bucket" => "tf-state", "prefixes" => %w[projects/ tenants/] }, {} ])
    expect(clean("state_bucket", { "bucket" => "tf-state", "prefixes" => "projects" }).last).to eq("prefixes" => "projects isn't a path ending in /, such as projects/")
    expect(clean("state_bucket", { "bucket" => "tf-state", "prefixes" => "projects, x" }).last).to eq("prefixes" => "projects, x aren't paths ending in /, such as projects/")
    expect(clean("state_bucket", { "bucket" => "tf-state", "prefixes" => " , " }).last).to eq("prefixes" => "can't be blank")
    expect(clean("state_bucket", { "bucket" => "tf-state", "prefixes" => "projects/, projects/fleet/" }).last).to eq("prefixes" => "mustn't list a prefix inside another")
    expect(clean("state_bucket", { "bucket" => "tf-state", "prefix" => "projects/" }).last).to eq("prefix" => "is not a setting of State bucket", "prefixes" => "can't be blank")
    expect(clean("state_bucket", { "bucket" => "A", "prefixes" => "projects/" }).last).to eq("bucket" => "must be a bucket name")
    dash = "https://fleet.example.com"
    expect(clean("fleet_cmdb", { "url" => "https://Fleet.lan/", "dashboard_url" => dash }).first).to eq("url" => "https://fleet.lan", "dashboard_url" => dash, "certificate_sha256" => nil)
    expect(clean("fleet_cmdb", { "url" => "https://fleet.lan:8443/x", "dashboard_url" => "https://Fleet.Example.com/" }).first)
      .to eq("url" => "https://fleet.lan:8443/x", "dashboard_url" => dash, "certificate_sha256" => nil)
    [ "http://fleet.lan", "https://u:p@fleet.lan", "https://fleet.lan?x=1", "https://exa mple", "fleet.lan" ].each do |url|
      expect(clean("fleet_cmdb", { "url" => url, "dashboard_url" => dash }).last).to eq("url" => "must be an https:// address with no user, query or fragment"), url
    end
    # The public dashboard address (owner, 2026-12-17): required, an origin, and not a secret.
    expect(clean("fleet_cmdb", { "url" => "https://fleet.lan" }).last).to eq("dashboard_url" => "can't be blank")
    expect(clean("fleet_cmdb", { "url" => "https://fleet.lan", "dashboard_url" => "https://fleet.example.com/app" }).last).to eq("dashboard_url" => "must be an https:// address with no path")
    expect(clean("fleet_cmdb", { "url" => "https://fleet.lan", "dashboard_url" => "http://fleet.example.com" }).last).to eq("dashboard_url" => "must be an https:// address with no user, query or fragment")
    expect(described_class.fetch("fleet_cmdb").field("dashboard_url")).to have_attributes(label: "Public dashboard address", optional: false, destination: false)
    # The public-name guard compares the API address with it (ADR 0015, review R107-S4).
    expect(clean("fleet_cmdb", { "url" => "https://Fleet.Example.com", "dashboard_url" => dash }))
      .to eq([ { "dashboard_url" => dash, "certificate_sha256" => nil }, { "url" => "must be Fleet Security's private agent hostname, not its public dashboard name" } ])
    expect(clean("fleet_cmdb", { "url" => "https://fleet.example.lan", "dashboard_url" => dash }).last).to eq({})
    expect(described_class.public_dashboard?("https://fleet.example.com", "https://fleet.example.com.")).to be(true) # a trailing dot on the setting (R107-N3)
    expect(described_class.public_dashboard?("https://exa mple", dash)).to be(false) # an address that can't be read isn't the dashboard's
    expect(described_class.public_dashboard?("https://fleet.example.com", "https://exa mple")).to be(false)
    expect(described_class.public_dashboard?("https://fleet.example.com", nil)).to be(false)
    expect(described_class.public_dashboard_host("dashboard_url" => "https://Fleet.example.com.")).to eq("Fleet.example.com")
    expect(described_class.public_dashboard_host({})).to be_nil
    expect(clean("github_app", nil).last).to eq("app_id" => "can't be blank", "repository" => "can't be blank")
    expect(clean("github_app", { "app_id" => "1048213", "repository" => 7 }).last).to eq("repository" => "can't be blank")
  end

  it "takes OPNsense's https address, and its key and secret apart, sealed as key:secret (ADR 0016)" do
    expect(clean("opnsense", { "url" => "https://OPNsense.lan/" })).to eq([ { "url" => "https://opnsense.lan", "certificate_sha256" => nil }, {} ])
    expect(clean("opnsense", { "url" => "http://opnsense.lan" }).last).to eq("url" => "must be an https:// address with no user, query or fragment")
    pair = ->(key, secret) { described_class.check_secret(described_class.fetch("opnsense").secret, { "key" => key, "secret" => secret }) }
    key, secret = "a" * 80, "b/+=" * 20
    expect(pair.(key, secret)).to eq([ "#{key}:#{secret}", nil ])
    expect(pair.(" key=#{key}\n", "secret=#{secret}")).to eq([ "#{key}:#{secret}", nil ]) # as in OPNsense's downloaded file
    expect(pair.("", " ")).to eq([ nil, nil ])
    expect(pair.(key, "")).to eq([ nil, "must be typed together: the API secret is blank" ])
    expect(pair.(nil, secret)).to eq([ nil, "must be typed together: the API key is blank" ])
    expect(pair.("short", secret)).to eq([ nil, "must be as OPNsense made them: check the API key" ])
    expect(pair.("#{key}:#{secret}", "#{secret} x")).to eq([ nil, "must be as OPNsense made them: check the API key and the API secret" ])
    expect(pair.([ key ], secret)).to eq([ nil, "must be text" ])
    expect(described_class.check_secret(described_class.fetch("opnsense").secret, "#{key}:#{secret}")).to eq([ nil, "must be text" ])
    expect(described_class.check_secret(described_class.fetch("opnsense").secret, nil)).to eq([ nil, nil ])
  end

  it "checks a credential for its kind, keeping a blank one" do
    secret = ->(key, value) { described_class.check_secret(described_class.fetch(key).secret, value) }
    expect(secret.("cloudflare", "")).to eq([ nil, nil ])
    expect(secret.("cloudflare", nil)).to eq([ nil, nil ])
    expect(secret.("cloudflare", "   ")).to eq([ nil, nil ])
    expect(secret.("cloudflare", [ "cf-token-abcdef" ])).to eq([ nil, "must be text" ])
    expect(secret.("cloudflare", " cf-token-abcdef ")).to eq([ "cf-token-abcdef", nil ])
    expect(secret.("cloudflare", "has space inside")).to eq([ nil, "must be at least 8 characters, with no spaces" ])
    expect(secret.("cloudflare", "x" * 20_000)).to eq([ nil, "is too long" ])
    key = { type: "service_account", private_key: "-----BEGIN PRIVATE KEY-----", client_email: "a@b.iam.gserviceaccount.com" }.to_json
    expect(secret.("state_bucket", key)).to eq([ key, nil ])
    [ "{", "[]", { type: "user" }.to_json ].each do |bad|
      expect(secret.("state_bucket", bad)).to eq([ nil, "must be a service account key file (JSON with type service_account)" ])
    end
  end

  it "takes VM access's Linux user and an OpenSSH private key (P4-INSTALL)" do
    provider = described_class.fetch("vm_access")
    expect(described_class.clean(provider, { "user" => "engineer" })).to eq([ { "user" => "engineer" }, {} ])
    expect(described_class.clean(provider, { "user" => "Root Admin" }).last).to eq("user" => "must be a Linux user name: lowercase letters, digits, _ and -")
    key = "-----BEGIN OPENSSH PRIVATE KEY-----\r\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmU=\r\n-----END OPENSSH PRIVATE KEY-----\r\n"
    expect(described_class.check_secret(provider.secret, key)).to eq([ "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmU=\n-----END OPENSSH PRIVATE KEY-----\n", nil ])
    [ "-----BEGIN RSA PRIVATE KEY-----\nabc\n-----END RSA PRIVATE KEY-----", "ssh-ed25519 AAAA", "-----BEGIN OPENSSH PRIVATE KEY-----\n$(rm -rf)\n-----END OPENSSH PRIVATE KEY-----" ].each do |bad|
      expect(described_class.check_secret(provider.secret, bad)).to eq([ nil, "must be an OpenSSH private key (-----BEGIN OPENSSH PRIVATE KEY-----)" ])
    end
  end

  it "takes the Backup bucket's name, bound into its box, and a bundle of three keys and an age identity (P5-AGENT)" do
    provider = described_class.fetch("backup_bucket")
    expect(described_class.clean(provider, { "bucket" => "op-works-backups" })).to eq([ { "bucket" => "op-works-backups" }, {} ])
    expect(provider.context("bucket" => "op-works-backups")).to eq("integration:backup_bucket|bucket=op-works-backups")
    credential = BackupBundle.credential
    expect(described_class.check_secret(provider.secret, " #{credential}\n")).to eq([ credential, nil ])
    expect(described_class.check_secret(provider.secret, BackupBundle.credential(age_identity: "x"))).to eq([ nil, "age_identity must be an age secret key (AGE-SECRET-KEY-1...)" ])
  end

  it "binds each provider to its own context and checker" do
    expect(described_class.keys).to eq(%w[vsphere vsphere_network github_app cloudflare state_bucket fleet_cmdb opnsense vm_access backup_bucket])
    expect(described_class.fetch("github_app").context("app_id" => "1", "repository" => "a/b")).to eq("integration:github_app|repository=a/b") # the key opens only for its repository
    expect(described_class.fetch("fleet_cmdb").context("url" => "https://fleet.lan")).to eq("integration:fleet_cmdb|url=https://fleet.lan")
    expect(described_class.fetch("fleet_cmdb").context("url" => "https://fleet.lan", "certificate_sha256" => "AB")).to eq("integration:fleet_cmdb|url=https://fleet.lan|certificate_sha256=AB")
    expect(described_class.fetch("vsphere").context("server" => "esxi.lan")).to eq("integration:vsphere|server=esxi.lan|certificate_sha256=") # saved boxes keep opening
    expect(described_class.fetch("vsphere").context("server" => "esxi.lan", "user" => "u")).to eq("integration:vsphere|server=esxi.lan|certificate_sha256=")
    expect(described_class::PROVIDERS.map(&:checker)).to all(be < Integrations::Check)
    expect(described_class.fetch("vsphere").field("server").kind).to eq(:host)
  end
end
