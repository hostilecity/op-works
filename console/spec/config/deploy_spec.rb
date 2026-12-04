require "rails_helper"
require "kamal"

# The roles config/deploy.yml renders (ADR 0011, R62-5): both hardened, the worker with no proxy, and no secret of one
# role in the other. Rendered with the dummy settings CI uses, as `kamal config` would.
RSpec.describe "config/deploy.yml" do
  SETTINGS = {
    "DEPLOY_SHA" => "abc123", "REGISTRY_USERNAME" => "ci", "KAMAL_REGISTRY_PASSWORD" => "x", "DEPLOY_USER" => "deploy",
    "SSH_CONFIG" => "/dev/null", "DEPLOY_HOST" => "console.lan", "APP_HOST" => "console.example.com",
    "TRUSTED_PROXIES" => "172.30.9.0/24, 192.168.1.10", "SECRET_KEY_BASE" => "x", "DATABASE_PASSWORD" => "x",
    "TLS_CERT_FILE" => "/dev/null", "TLS_KEY_FILE" => "/dev/null"
  }.freeze

  def rendered(**overrides)
    settings = SETTINGS.merge(overrides)
    saved = settings.keys.index_with { |key| ENV[key] }
    settings.each { |key, value| ENV[key] = value }
    Kamal::Configuration.create_from(config_file: Rails.root.join("config/deploy.yml"), version: "abc123")
  ensure
    saved.each { |key, value| ENV[key] = value }
  end

  let(:config) { rendered }

  def options(role) = Shellwords.split(config.role(role).option_args.join(" "))

  def env(role) = config.role(role).env("console.lan")

  it "has a web and a worker role on the console VM" do
    expect(config.roles.map(&:name)).to eq(%w[web worker])
    expect(config.all_hosts).to eq([ "console.lan" ])
  end

  it "runs both roles hardened: no capabilities, no privilege gain, read-only with sized tmpfs, a memory limit" do
    %w[web worker].each do |role|
      flags = options(role).join(" ")
      expect(flags).to include("--cap-drop ALL", "--security-opt no-new-privileges", "--read-only", "--tmpfs /tmp:size=", "--tmpfs /rails/tmp:size=", "--memory "), role
    end
  end

  it "puts only web behind kamal-proxy, with the /up health check, and gives the worker its own volume" do
    expect(config.role("web").running_proxy?).to be(true)
    expect(config.role("worker").running_proxy?).to be(false)
    expect(config.role("worker").cmd).to eq("bin/jobs")
    expect(options("worker").join(" ")).to include("--volume console_worker:/rails/storage")
    expect(options("web").join(" ")).not_to include("--volume")
  end

  it "routes APP_HOST and the origin, and tells the app the origin even when ORIGIN_HOST is unset (R62-4)" do
    web = config.role("web")
    expect(web.proxy.hosts).to eq(%w[console.example.com console.lan])
    expect(env("web").clear).to include("ORIGIN_HOST" => "console.lan", "APP_HOST" => "console.example.com")

    with_origin = rendered("ORIGIN_HOST" => "console-origin.example.com")
    expect(with_origin.role("web").proxy.hosts).to eq(%w[console.example.com console-origin.example.com])
    expect(with_origin.role("web").env("console.lan").clear).to include("ORIGIN_HOST" => "console-origin.example.com")
  end

  it "gives the sign-in secrets to web only: the worker boots without them (P1-ACCESS, AC-1.3)" do
    config = rendered("GOOGLE_CLIENT_ID" => "client", "GOOGLE_CLIENT_SECRET" => "x", "SECOND_FACTOR_KEY" => "x")
    web = config.role("web").env("console.lan")
    worker = config.role("worker").env("console.lan")
    expect(web.secret_keys).to contain_exactly("SECRET_KEY_BASE", "DATABASE_PASSWORD", "GOOGLE_CLIENT_SECRET", "SECOND_FACTOR_KEY")
    expect(web.clear).to include("GOOGLE_CLIENT_ID" => "client")
    expect(worker.secret_keys).to contain_exactly("SECRET_KEY_BASE", "DATABASE_PASSWORD")
    expect(worker.clear).to include("CONSOLE_ROLE" => "worker")
    expect(worker.clear).not_to include("GOOGLE_CLIENT_ID")
  end

  # AC-1.3: the web container's configuration holds no provider credential and nothing that decrypts one. Credentials are
  # sealed in the database; only the worker has the private key that opens them (ADR 0003, P1-INTEGRATIONS).
  it "gives the credentials private key to the worker only, and no provider credential to either role (AC-1.3)" do
    config = rendered("CREDENTIALS_PUBLIC_KEY" => "public", "CREDENTIALS_PRIVATE_KEY" => "x", "GOOGLE_CLIENT_SECRET" => "x", "SECOND_FACTOR_KEY" => "x")
    web = config.role("web").env("console.lan")
    worker = config.role("worker").env("console.lan")
    expect(worker.secret_keys).to include("CREDENTIALS_PRIVATE_KEY")
    expect(web.secret_keys).not_to include("CREDENTIALS_PRIVATE_KEY")
    expect([ web.clear, worker.clear ]).to all(include("CREDENTIALS_PUBLIC_KEY" => "public"))
    provider = /VSPHERE|CLOUDFLARE|GITHUB|GOOGLE_APPLICATION|GCS|FLEET|TF_VAR|AWS|B2_|PRIVATE/
    expect(web.secret_keys.grep(provider) + web.clear.keys.grep(provider)).to be_empty
    expect(worker.secret_keys.grep(provider)).to eq([ "CREDENTIALS_PRIVATE_KEY" ])
  end

  it "keeps values out of the file: secrets are only named" do
    expect(env("web").secret_keys).to include("SECRET_KEY_BASE", "DATABASE_PASSWORD")
    expect(File.read(Rails.root.join("config/deploy.yml"))).not_to match(/(SECRET_KEY_BASE|PASSWORD):\s*["']?\w/)
    expect(File.read(Rails.root.join(".kamal/secrets")).lines.grep_v(/\A\s*#/).reject(&:blank?)).to all(match(/\A[A-Z_]+=\$/))
  end
end
