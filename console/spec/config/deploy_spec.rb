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

  # Kamal refuses to deploy to an older one (GHSA-4php-9m4f-pxp7): a new Kamal that needs more than this says so here.
  it "runs the kamal-proxy this Kamal needs, which the Deploy workflow puts in an older one's place" do
    run = config.proxy_run("console.lan")
    expect(run.image).to eq("basecamp/kamal-proxy:#{Kamal::Configuration::Proxy::Run::MINIMUM_VERSION}")
    # Hardened, and idle connections kept longer than cloudflared's 90 seconds.
    expect(Shellwords.split(run.docker_options_args.join(" ")).join(" ")).to include("--cap-drop ALL --cap-add NET_BIND_SERVICE --env KAMAL_PROXY_IDLE_TIMEOUT=120s --security-opt no-new-privileges")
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

  # P1-DEPLOY: web may only have keys on this list, so a new one fails here until it is reviewed (AC-1.3).
  WEB_ALLOWED = %w[SECRET_KEY_BASE DATABASE_PASSWORD SENTRY_DSN GOOGLE_CLIENT_SECRET SECOND_FACTOR_KEY DEPLOY_TOKEN
                   APP_REVISION APP_HOST ORIGIN_HOST TRUSTED_PROXIES PGHOST DATABASE_NAME DATABASE_USER RAILS_LOG_LEVEL
                   CREDENTIALS_PUBLIC_KEY GOOGLE_CLIENT_ID WORKER_STOP_TIMEOUT].freeze
  EVERYTHING = {
    "ORIGIN_HOST" => "origin.example.com", "PGHOST" => "postgres", "DATABASE_NAME" => "console_production", "DATABASE_USER" => "console",
    "RAILS_LOG_LEVEL" => "info", "CREDENTIALS_PUBLIC_KEY" => "public", "CREDENTIALS_PRIVATE_KEY" => "x", "GOOGLE_CLIENT_ID" => "client",
    "GOOGLE_CLIENT_SECRET" => "x", "SECOND_FACTOR_KEY" => "x", "DEPLOY_TOKEN" => "x", "SMTP_ADDRESS" => "email-smtp.example.com",
    "SMTP_PORT" => "587", "SMTP_USERNAME" => "user", "SMTP_PASSWORD" => "x", "MAIL_FROM" => "console@example.com", "ALERT_EMAIL" => "ops@example.com",
    "SENTRY_DSN" => "x"
  }.freeze

  it "gives web only the keys on its allowlist, with every setting given (P1-DEPLOY, AC-1.3)" do
    web = rendered(**EVERYTHING).role("web").env("console.lan")
    expect(web.secret_keys + web.clear.keys - WEB_ALLOWED).to eq([])
  end

  # Kamal reads role secrets only from .kamal/secrets: one listed in deploy.yml but not there fails the role's boot (R74-1).
  it "finds every secret each role is given in .kamal/secrets" do
    secrets = { "SECRET_KEY_BASE" => "s", "DATABASE_PASSWORD" => "d", "GOOGLE_CLIENT_SECRET" => "g", "SECOND_FACTOR_KEY" => "k",
                "DEPLOY_TOKEN" => "t", "CREDENTIALS_PRIVATE_KEY" => "p", "SMTP_PASSWORD" => "m", "SENTRY_DSN" => "e" }
    config = rendered(**EVERYTHING.merge(secrets))
    # Reading .kamal/secrets runs its $(cat "$TLS_CERT_FILE"): the PEM files stay named while it is read, or cat prints
    # "cat: '': No such file or directory" to the log.
    files = SETTINGS.slice("TLS_CERT_FILE", "TLS_KEY_FILE")
    saved = secrets.merge(files).keys.index_with { ENV[_1] }
    secrets.merge(files).each { ENV[_1] = _2 }
    %w[web worker].each do |role|
      env = config.role(role).secrets_io("console.lan").read
      config.role(role).env("console.lan").secret_keys.each { |key| expect(env).to include("#{key}=#{secrets.fetch(key)}"), "#{role}: #{key}" }
    end
  ensure
    saved&.each { ENV[_1] = _2 }
  end

  it "gives the worker the mail settings and SMTP password, never web" do
    config = rendered(**EVERYTHING)
    worker = config.role("worker").env("console.lan")
    expect(worker.secret_keys).to include("SMTP_PASSWORD")
    expect(worker.clear).to include("SMTP_ADDRESS" => "email-smtp.example.com", "ALERT_EMAIL" => "ops@example.com", "MAIL_FROM" => "console@example.com")
    expect(config.role("web").env("console.lan").secret_keys).not_to include("SMTP_PASSWORD")
  end

  it "gives both roles SENTRY_DSN as a secret when it is set, and neither when it isn't (ADR 0019)" do
    with = rendered(**EVERYTHING)
    without = rendered(**EVERYTHING.except("SENTRY_DSN"))
    %w[web worker].each do |role|
      expect(with.role(role).env("console.lan").secret_keys).to include("SENTRY_DSN")
      expect(without.role(role).env("console.lan").secret_keys).not_to include("SENTRY_DSN")
    end
  end

  it "lets a stopping worker finish its run: a long stop timeout, and Solid Queue's two minutes inside it (P1-DEPLOY)" do
    worker = rendered.role("worker")
    expect(worker.stop_args).to eq([ "-t", 10_800 ])
    expect(worker.env("console.lan").clear).to include("SOLID_QUEUE_SHUTDOWN_TIMEOUT" => "10680", "WORKER_STOP_TIMEOUT" => "10800")
    expect(rendered.role("web").env("console.lan").clear).to include("WORKER_STOP_TIMEOUT" => "10800") # the pause's length
    expect(rendered("WORKER_STOP_TIMEOUT" => "3600").role("worker").env("console.lan").clear).to include("SOLID_QUEUE_SHUTDOWN_TIMEOUT" => "3480")
    expect { rendered("WORKER_STOP_TIMEOUT" => "60") }.to raise_error(/at least 600 seconds/)
    expect(config.role("web").stop_args).to eq([]) # web drains through kamal-proxy instead
  end

  it "keeps values out of the file: secrets are only named" do
    expect(env("web").secret_keys).to include("SECRET_KEY_BASE", "DATABASE_PASSWORD")
    expect(File.read(Rails.root.join("config/deploy.yml"))).not_to match(/(SECRET_KEY_BASE|PASSWORD):\s*["']?\w/)
    expect(File.read(Rails.root.join(".kamal/secrets")).lines.grep_v(/\A\s*#/).reject(&:blank?)).to all(match(/\A[A-Z_]+=\$/))
  end

  it "serves the image build's preseed from an accessory on IMAGE_BUILD_HTTP alone, never from the worker (P3-BUILD, R93-1)" do
    expect(config.accessories).to be_empty
    expect(options("worker").join(" ")).to include("--volume console_preseed:/rails/preseed")
    config = rendered("IMAGE_BUILD_HTTP" => "192.168.1.10:8800")
    worker = Shellwords.split(config.role("worker").option_args.join(" "))
    expect(worker).not_to include("--publish") # Kamal starts the new worker before stopping the old: a port would clash
    expect(config.role("worker").env("console.lan").clear).to include("IMAGE_BUILD_HTTP" => "192.168.1.10:8800")
    expect(config.role("worker").env("console.lan").clear).not_to have_key("IMAGE_BUILD_NETWORK") # today's network
    expect(rendered("IMAGE_BUILD_NETWORK" => "t_images").role("worker").env("console.lan").clear).to include("IMAGE_BUILD_NETWORK" => "t_images")
    preseed = config.accessory("preseed")
    expect(preseed.port).to eq("192.168.1.10:8800:8080")
    expect(preseed.volume_args).to eq([ "--volume", "console_preseed:/srv:ro" ])
    expect(preseed.publish_args).to eq([ "--publish", "192.168.1.10:8800:8080" ])
    expect(preseed.cmd).to eq("httpd -f -p 8080 -h /srv")
    flags = Shellwords.split(preseed.option_args.join(" ")).join(" ")
    expect(flags).to include("--cap-drop ALL", "--read-only", "--user 65534:65534", "--security-opt no-new-privileges")
    [ "0.0.0.0:8800", "8.8.8.8:8800", "192.168.1.10:80", "192.168.1.10" ].each do |value|
      expect { rendered("IMAGE_BUILD_HTTP" => value) }.to raise_error(/IMAGE_BUILD_HTTP must be/), value
    end
  end
end
