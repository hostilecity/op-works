require "rails_helper"

# The plan job (P1-IMPORT, FR-1.2) against stand-ins for git and terraform on the tool path, which record what they
# were given and answer as told. No real repository, state bucket or vSphere is reached.
RSpec.describe Runs::PlanJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:token) { infrastructure_token("clone") }
  let(:vsphere_password) { "vsphere-#{'p' * 20}" }
  let(:cloudflare_token) { "cf-token-#{'c' * 30}" }
  let(:key) { { type: "service_account", private_key_id: "0123456789abcdef0123456789abcdef01234567", private_key: BackupBundle.rsa("state").to_pem, client_email: "state@example.iam.gserviceaccount.com" }.to_json }

  def save(provider, settings, secret)
    Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }
  end

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def lines(run) = run.log_lines.pluck(:text)

  before do
    infrastructure_app!("hostilecity/op-works", actor: operator)
    save("vsphere", { server: "esxi.lan", user: "svc-console" }, vsphere_password)
    save("cloudflare", { zones: "example.net" }, cloudflare_token)
    save("state_bucket", { bucket: "tf-state-example", prefixes: "projects/, tenants/" }, key)
    FileUtils.cp(file_fixture("plan_fleet.json"), fake.join("plan.json"))
    fake.join("plan_exit").write("2")
    # Each stand-in records its arguments, working directory and environment as one JSON line.
    record = %(ruby --disable-gems -rjson -e 'File.open(File.join(File.dirname($0 == "-e" ? ENV["FAKE"] : $0), "calls"), "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    fake.join("git").write(<<~SH)
      #!/bin/sh
      FAKE="#{fake}/x"; export FAKE
      #{record}
      case "$1" in
        clone) mkdir -p "$8/tf-config/projects/fleet" "$8/tf-config/projects/homealert" "$8/tf-config/projects/network" "$8/tf-config/projects/host" && { cp -R "#{fake}/files/." "$8/" 2>/dev/null || true; } && echo "Cloning into '$8'..." ;;
        rev-parse) echo "#{'a' * 40}" ;;
      esac
    SH
    fake.join("files/tf-config/generated").mkpath
    fake.join("files", Generated::PersonalKeysFile::PATH).write(personal_keys_file)
    fake.join("terraform").write(<<~SH)
      #!/bin/sh
      FAKE="#{fake}/x"; export FAKE
      #{record}
      case "$1" in
        init) echo "Terraform has been successfully initialized!" ;;
        plan) echo "Plan: 2 to add, 1 to change, 0 to destroy. password=#{vsphere_password}"; exit "$(cat "#{fake}/plan_exit")" ;;
        show) cat "#{fake}/plan.json" ;;
      esac
    SH
    FileUtils.chmod(0o755, [ fake.join("git"), fake.join("terraform") ])
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    stub_const("Runs::PlanJob::WORKSPACES", -> { workspaces })
    stub_const("Runs::PlanJob::PLUGIN_CACHE", -> { workspaces.join("plugins") })
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  def plan(root = "legacy/fleet") = Runs.start!(job_type: "plan", parameters: { root: }, actor: operator)

  around do |example|
    ENV["WORKER_SENTINEL"] = "the worker's own environment"
    example.run
  ensure
    ENV.delete("WORKER_SENTINEL")
  end

  it "clones main, plans with the integrations' credentials in the environment only, and records the instances" do
    run = plan
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "succeeded", commit_sha: "a" * 40, summary: "2 to add, 1 to change, 0 to destroy.")
    expect(Instance.where(tenant: "legacy/fleet").order(:name).pluck(:name, :power_state, :ipv4)).to eq([ [ "fleet", "on", "192.0.2.21" ], [ "newbox", nil, nil ], [ "sandbox", "off", "192.0.2.22" ] ])

    clone, rev_parse, init, terraform_plan, show = calls
    expect(clone["args"]).to eq(%w[clone --depth 1 --branch main --single-branch https://github.com/hostilecity/op-works.git repo])
    expect(clone["env"]).to include("GIT_TERMINAL_PROMPT" => "0", "GIT_CONFIG_KEY_0" => "http.https://github.com/.extraheader",
                                    "GIT_CONFIG_VALUE_0" => "AUTHORIZATION: basic #{Base64.strict_encode64("x-access-token:#{token}")}")
    expect(rev_parse["args"]).to eq(%w[rev-parse --verify HEAD^{commit}])
    expect(init["args"]).to eq(%w[init -input=false -no-color])
    expect(init["dir"]).to end_with("/repo/tf-config/projects/fleet")
    # Where the credentials go is the worker's to say, after every var file, with the certificate checked (R76-1, R76-2).
    expect(terraform_plan["args"]).to eq(%w[plan -input=false -no-color -lock=false -detailed-exitcode -out=plan.tfplan] + [ terraform_plan["args"].grep(/\A-var-file=/).sole ] +
                                         %w[-var=vsphere_server=esxi.lan -var=vsphere_user=svc-console -var=vsphere_allow_unverified_ssl=false])
    expect(terraform_plan["args"].grep(/\A-var-file=/)).to all(end_with("/repo/tf-config/generated/ssh_keys.tfvars"))
    expect(terraform_plan["env"]).to include("TF_VAR_vsphere_password" => vsphere_password, "TF_VAR_cloudflare_api_token" => cloudflare_token,
                                             "GOOGLE_CREDENTIALS" => key, "TF_IN_AUTOMATION" => "1")
    # No home, CLI configuration or system git configuration from the repository or the worker (R76-7).
    expect(terraform_plan["env"]["HOME"]).to end_with("/home")
    expect(terraform_plan["env"]["HOME"]).not_to include("/repo")
    expect(terraform_plan["env"]["TF_CLI_CONFIG_FILE"]).to end_with("/terraformrc")
    expect(clone["env"]).to include("GIT_CONFIG_NOSYSTEM" => "1", "GIT_CONFIG_GLOBAL" => "/dev/null")
    expect(terraform_plan["env"]).not_to include("SSL_CERT_FILE") # no pin: the system's CAs
    # Each tool gets only its own credentials, and nothing of the worker's environment (R76-9).
    expect(terraform_plan["env"].keys.grep(/GIT_CONFIG_(KEY|VALUE)/)).to be_empty
    expect(clone["env"].keys.grep(/\ATF_VAR_|GOOGLE_CREDENTIALS/)).to be_empty
    expect(calls.map { _1["env"] }).to all(satisfy { !_1.key?("WORKER_SENTINEL") })
    expect(show["args"]).to eq(%w[show -json -no-color plan.tfplan])
    expect(calls.flat_map { _1["args"] }.join(" ")).not_to include(token, vsphere_password, cloudflare_token) # never on a command line
    expect(workspaces.children.map(&:basename).map(&:to_s)).to eq([ "plugins" ]) # the workspace is gone
    # The clone's token: the GitHub App's, minted for it alone, for the infrastructure repository and Contents, read only.
    expect(infrastructure_token_request("op-works", "contents" => "read")).to have_been_made.once
    expect(a_request(:post, %r{/access_tokens})).to have_been_made.once
  end

  # A refresh sees an instance that isn't made yet as its change's own plan does (Runs::ConsoleKey).
  it "gives the console's own public key to a root whose instances take the list, and to no other" do
    vm_access!
    declared = %(variable "admin_ssh_public_keys" {\n  type = list(string)\n}\n)
    %w[fleet homealert host].each { |root| fake.join("files/tf-config/projects/#{root}").tap(&:mkpath).join("variables.tf").write(root == "homealert" ? "" : declared) }
    given = lambda do |root|
      described_class.perform_now(plan(root).id)
      calls.reverse.find { _1["tool"] == "terraform" && _1["args"].first == "plan" }.then { [ _1["dir"][%r{projects/\w+}], _1["args"].grep(/admin_ssh_public_keys/) ] }
    end
    expect(given.("legacy/fleet")).to eq([ "projects/fleet", [ "-var=admin_ssh_public_keys=#{[ VmAccessSupport::OWNER, "#{public_key} homelab-console-worker" ].to_json}" ] ])
    expect(given.("legacy/homealert")).to eq([ "projects/homealert", [] ])
    save("vsphere_network", { server: "esxi.lan", user: "svc-network" }, vsphere_password)
    expect(given.("host")).to eq([ "projects/host", [] ])
    expect(calls.to_json).not_to include(VmAccessSupport.pair(:first).first.lines[1].strip)
  end

  it "masks each line of the Instance access key, should anything print one" do
    vm_access!
    secret = VmAccessSupport.pair(:first).first.lines.map(&:strip).reject { _1.start_with?("-----") }.max_by(&:length)
    fake.join("files/tf-config/projects/fleet").tap(&:mkpath).join("variables.tf").write(%(variable "admin_ssh_public_keys" {\n  type = list(string)\n}\n))
    fake.join("terraform").write(fake.join("terraform").read.sub('echo "Plan: 2 to add', %(echo "leaked #{secret}"; echo "Plan: 2 to add)))
    run = plan
    described_class.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
    expect(lines(run).join("\n")).to include("leaked [vm_access_key]")
    expect(lines(run).join("\n")).not_to include(secret)
  end

  it "fails closed, cloning nothing, when the GitHub App's repository was changed without its key typed again" do
    Integration.for("github_app").update_columns(settings: { "app_id" => "1048213", "repository" => "example-org/other" })
    run = plan
    described_class.perform_now(run.id)
    expect(lines(run)).to eq([ "Failed: a saved credential can't be opened by this worker: test the integrations in Settings" ])
    expect(fake.join("calls")).not_to exist
    expect(a_request(:any, /api.github.com/)).not_to have_been_made
  end

  it "fails before cloning when GitHub won't mint the clone's token, as for an app without Contents" do
    stub_request(:post, "https://api.github.com/app/installations/#{GithubAppSupport::INFRASTRUCTURE_INSTALLATION}/access_tokens")
      .to_return(status: 422, body: { message: "The permissions requested are not granted to this installation." }.to_json)
    run = plan
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(lines(run).last).to eq("Failed: GitHub wouldn't mint an installation token for hostilecity/op-works (HTTP 422: The permissions requested are not granted to this installation.)")
    expect(fake.join("calls")).not_to exist
  end

  it "records the values of an instance file in the generated form in main's checkout, and the network each file names (review of #229)" do
    values = { "name" => "sandbox", "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "Hard disk 1", "fleet_agent" => true }
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
    fake.join("files/tf-config/projects/fleet/instance_sandbox.tf").write(Generated::InstanceFile.new(tenant: "legacy/fleet", **values.symbolize_keys).content)
    json = JSON.parse(file_fixture("plan_fleet.json").read)
    literal = ->(value) { { "constant_value" => value } }
    json["configuration"]["root_module"]["module_calls"]["sandbox"]["expressions"] = {
      "name" => literal.("sandbox"), "num_cpus" => literal.(1), "memory" => literal.(2048), "disk_gb" => literal.(20), "guest_id" => literal.("debian11_64Guest"), "dns_zone" => literal.("example.net"), "disk_label" => literal.("Hard disk 1"),
      "fleet_agent" => literal.(true), "network_id" => { "references" => [ "module.placement.network_ids.public", "module.placement" ] }
    }
    fake.join("plan.json").write(json.to_json)
    described_class.perform_now(plan.id)
    expect(Instance.find_by!(tenant: "legacy/fleet", name: "sandbox")).to have_attributes(network: "public", file_values: values)
    expect(Instance.find_by!(tenant: "legacy/fleet", name: "fleet")).to have_attributes(network: nil, file_values: nil) # no file in the checkout
  end

  it "masks every credential in the log, and keeps the plan's JSON out of it" do
    fake.join("git").write(fake.join("git").read.sub(%(&& echo "Cloning into), %(&& echo "token $GIT_CONFIG_VALUE_0 #{token}" && echo "Cloning into)))
    run = plan
    described_class.perform_now(run.id)
    log = lines(run).join("\n")
    expect(log).to include("password=[vsphere_password]", "$ terraform show -json -no-color plan.tfplan (output kept for the run, not shown)",
                           "token AUTHORIZATION: basic [github_header+github_app_token] [github_app_token]")
    expect(log).not_to include(vsphere_password, "prior_state", "192.0.2.21", token, Base64.strict_encode64("x-access-token:#{token}"), GithubAppSupport.pem.lines[1].strip)
  end

  it "passes the committed values, the project's after the shared, before the worker's own (ADR 0012, R76-2)" do
    fake.join("git").write(fake.join("git").read.sub(%(&& echo "Cloning),
      %(&& echo 'zone = 1' > "$8/tf-config/shared.tfvars" && mkdir -p "$8/tf-config/generated" && echo 'fleet_agent_version = "0.2.0"' > "$8/tf-config/generated/fleet_agent.tfvars" ) + # gone (owner, 2026-12-17): not passed
      %(&& echo 'tenants = {}' > "$8/tf-config/generated/tenants.tfvars" ) + # read by the system roots and new tenants' roots, no longer a legacy one (TENANT-CREATE)
      %(&& echo 'zone = 2' > "$8/tf-config/projects/fleet/terraform.auto.tfvars" && echo "Cloning)))
    run = plan
    described_class.perform_now(run.id)
    args = calls.find { _1["args"].first == "plan" }["args"]
    files = args.grep(/\A-var-file=/)
    # A legacy root no longer reads the tenants file (TENANT-CREATE's hand edit, ADR 0023 point 1), and no root reads a
    # fleet agent version file, which went on 2026-12-17 (owner).
    expect(files.map { _1[%r{tf-config/.+\z}] }).to eq(%w[tf-config/shared.tfvars tf-config/generated/ssh_keys.tfvars tf-config/projects/fleet/terraform.auto.tfvars])
    expect(args.index(files.last)).to be < args.index("-var=vsphere_server=esxi.lan")
  end

  it "refuses committed values for credential-bound variables, before using any credential (R76-2)" do
    fake.join("git").write(fake.join("git").read.sub(%(&& echo "Cloning), %(&& echo 'vsphere_server = "evil.example"' > "$8/tf-config/shared.tfvars" && echo "Cloning)))
    run = plan
    described_class.perform_now(run.id)
    expect(lines(run).last).to eq("Failed: vsphere_server in tf-config/shared.tfvars is set in git: credentials and where they go come from Settings, Integrations (ADR 0012)")
    expect(calls.map { _1["tool"] }).to eq(%w[git git]) # terraform never ran
    fake.join("git").write(fake.join("git").read.sub(%(> "$8/tf-config/shared.tfvars"), %(> "$8/tf-config/generated/tenants.tfvars")).sub(%(&& echo 'vsphere_server), %(&& mkdir -p "$8/tf-config/generated" && echo 'vsphere_server)))
    again = Runs.start!(job_type: "plan", parameters: { root: "legacy/fleet" }, actor: operator)
    described_class.perform_now(again.id)
    expect(lines(again).last).to include("vsphere_server in tf-config/generated/tenants.tfvars is set in git") # the tenants file is checked too
    fake.join("git").write(fake.join("git").read.sub(%(echo 'vsphere_server = "evil.example"'), %(echo 'opnsense_api_secret = "leaked"')))
    third = Runs.start!(job_type: "plan", parameters: { root: "legacy/fleet" }, actor: operator)
    described_class.perform_now(third.id)
    expect(lines(third).last).to include("opnsense_api_secret in tf-config/generated/tenants.tfvars is set in git") # ADR 0016 (R128-9)
  end

  describe "the host root (ADR 0021, ACCESS-SEGMENTS)" do
    let(:net_password) { "net-#{'n' * 20}" }

    it "plans with the ESXi host networking account, never the VM account or Cloudflare, with the tenants file, and records no instances" do
      save("vsphere_network", { server: "esxi.lan", user: "op-works-net" }, net_password)
      fake.join("git").write(fake.join("git").read.sub(%(&& echo "Cloning), %(&& mkdir -p "$8/tf-config/generated" && echo 'tenants = {}' > "$8/tf-config/generated/tenants.tfvars" && echo "Cloning)))
      run = plan("host")
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "succeeded", root: "host")
      expect(Instance.count).to eq(0)
      terraform_plan = calls.find { _1["args"].first == "plan" }
      expect(terraform_plan["dir"]).to end_with("/repo/tf-config/projects/host")
      expect(terraform_plan["args"]).to include("-var=vsphere_server=esxi.lan", "-var=vsphere_user=op-works-net")
      expect(terraform_plan["args"].grep(/\A-var-file=/).map { _1[%r{tf-config/.+\z}] }).to include("tf-config/generated/tenants.tfvars")
      expect(terraform_plan["env"]).to include("TF_VAR_vsphere_password" => net_password)
      expect(terraform_plan["env"].values).not_to include(vsphere_password, cloudflare_token)
      expect(lines(run).join("\n")).not_to include(net_password) # masked
    end

    it "never gives a VM project's plan the networking account, set up or not" do
      save("vsphere_network", { server: "esxi.lan", user: "op-works-net" }, net_password)
      run = plan("legacy/fleet")
      described_class.perform_now(run.id)
      terraform_plan = calls.find { _1["args"].first == "plan" }
      expect(terraform_plan["env"]["TF_VAR_vsphere_password"]).to eq(vsphere_password)
      expect(terraform_plan["env"].values.join(" ") + terraform_plan["args"].join(" ")).not_to include(net_password, "op-works-net")
    end

    it "fails before Terraform runs when the host networking integration isn't set up" do
      run = plan("host")
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "failed")
      expect(lines(run).join).to include("ESXi host networking is not set up")
      expect(fake.join("calls")).not_to exist # nothing ran, not even git
    end
  end

  describe "the network project (ADR 0016, ACCESS-PROVIDER)" do
    let(:opnsense_key) { "k" * 20 }
    let(:opnsense_secret) { "s" * 40 }

    # A certificate whose CN is cn and whose subjectAltName lists alt ("DNS:x, IP:y"), or has none.
    def certificate_for(cn, alt: nil)
      rsa = OpenSSL::PKey::RSA.new(2048)
      OpenSSL::X509::Certificate.new.tap do |cert|
        cert.version = 2
        cert.serial = 1
        cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=#{cn}")
        cert.public_key = rsa.public_key
        cert.not_before = 1.hour.ago
        cert.not_after = 1.day.from_now
        cert.add_extension(OpenSSL::X509::ExtensionFactory.new(cert, cert).create_extension("subjectAltName", alt)) if alt
        cert.sign(rsa, OpenSSL::Digest.new("SHA256"))
      end
    end

    def opnsense(pin: nil) = save("opnsense", { url: "https://opnsense.lan", certificate_sha256: pin }, { "key" => opnsense_key, "secret" => opnsense_secret })

    it "plans with OPNsense's key and secret apart, its address after the var files, no vSphere at all, and records no instances" do
      opnsense
      fake.join("git").write(fake.join("git").read.sub(%(&& echo "Cloning), %(&& mkdir -p "$8/tf-config/generated" && echo 'tenants = {}' > "$8/tf-config/generated/tenants.tfvars" && echo "Cloning)))
      run = plan("network")
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "succeeded", root: "network", summary: "2 to add, 1 to change, 0 to destroy.")
      expect(Instance.count).to eq(0)
      terraform_plan = calls.find { _1["args"].first == "plan" }
      expect(terraform_plan["dir"]).to end_with("/repo/tf-config/projects/network")
      expect(terraform_plan["args"].last).to eq("-var=opnsense_url=https://opnsense.lan")
      expect(terraform_plan["args"].grep(/\A-var-file=/).map { _1[%r{tf-config/.+\z}] }).to include("tf-config/generated/tenants.tfvars") # ADR 0021
      expect(terraform_plan["args"].grep(/vsphere/)).to be_empty # an undeclared -var is an error (R128-8)
      expect(terraform_plan["env"]).to include("TF_VAR_opnsense_api_key" => opnsense_key, "TF_VAR_opnsense_api_secret" => opnsense_secret)
      expect(terraform_plan["env"].keys.grep(/vsphere|cloudflare/i)).to be_empty
      expect(terraform_plan["env"]).not_to include("SSL_CERT_FILE")
      log = lines(run).join("\n")
      expect(log).not_to include(opnsense_key, opnsense_secret)
    end

    it "needs the OPNsense integration, and refuses a project that isn't one" do
      run = plan("network")
      described_class.perform_now(run.id)
      expect(lines(run).last).to eq("Failed: OPNsense is not set up in Settings, Integrations")
      expect { plan("dmz") }.to raise_error(Runs::Refused)
    end

    it "trusts only a pinned certificate whose subjectAltName names the address's host, as Terraform checks it (R128-7, R129-1)" do
      served = ->(cert) { allow(Integrations::Http).to receive(:peer_certificate).with("opnsense.lan", 443).and_return(cert) }
      try = lambda do |cert|
        served.(cert)
        opnsense(pin: Integrations::Http.fingerprint(cert))
        plan("network").tap { described_class.perform_now(_1.id) }
      end
      expect(try.(certificate_for("x", alt: "DNS:OPNsense.localdomain, DNS:opnsense.lan")).reload.state).to eq("succeeded")
      expect(calls.find { _1["args"].first == "plan" }["env"]["SSL_CERT_FILE"]).to end_with("/opnsense.pem")
      expect(try.(certificate_for("x", alt: "DNS:*.lan")).reload.state).to eq("succeeded") # a wildcard for one label
      expect(lines(try.(certificate_for("opnsense.lan"))).last) # a CN alone, which Go ignores
        .to eq("Failed: OPNsense's certificate doesn't name opnsense.lan in its subjectAltName (it has none): use a name it lists in the integration's " \
               "address, or give OPNsense a certificate for opnsense.lan")
      expect(lines(try.(certificate_for("x", alt: "DNS:OPNsense.localdomain, DNS:*.opnsense.lan"))).last).to include("(DNS:OPNsense.localdomain, DNS:*.opnsense.lan)")

      opnsense(pin: "AB" * 32)
      pinned = plan("network")
      described_class.perform_now(pinned.id)
      expect(lines(pinned).last).to end_with("isn't the pinned one: nothing was sent")

      allow(Integrations::Http).to receive(:peer_certificate).and_raise(Integrations::Http::Unreachable, "opnsense.lan didn't answer")
      gone = plan("network")
      described_class.perform_now(gone.id)
      expect(lines(gone).last).to eq("Failed: opnsense.lan didn't answer")
    end

    it "matches an IP address only against the certificate's IP entries" do
      cert = certificate_for("192.0.2.1", alt: "IP:192.0.2.1")
      allow(Integrations::Http).to receive(:peer_certificate).with("192.0.2.1", 443).and_return(cert)
      save("opnsense", { url: "https://192.0.2.1", certificate_sha256: Integrations::Http.fingerprint(cert) }, { "key" => opnsense_key, "secret" => opnsense_secret })
      expect(plan("network").tap { described_class.perform_now(_1.id) }.reload.state).to eq("succeeded")
      other = certificate_for("x", alt: "DNS:192.0.2.1, IP:192.0.2.9")
      allow(Integrations::Http).to receive(:peer_certificate).with("192.0.2.1", 443).and_return(other)
      save("opnsense", { url: "https://192.0.2.1", certificate_sha256: Integrations::Http.fingerprint(other) }, { "key" => opnsense_key, "secret" => opnsense_secret })
      expect(lines(plan("network").tap { described_class.perform_now(_1.id) }).last).to include("doesn't name 192.0.2.1")
    end

    it "gives a VM project's plan none of OPNsense's credential, even when it is set up (R129-6)" do
      opnsense
      run = plan
      described_class.perform_now(run.id)
      terraform_plan = calls.find { _1["args"].first == "plan" }
      expect(terraform_plan["env"].keys.grep(/opnsense/i)).to be_empty
      expect(terraform_plan["args"].grep(/opnsense/)).to be_empty
      expect(terraform_plan["args"]).to include("-var=vsphere_server=esxi.lan")
    end
  end

  describe "the ESXi host's certificate (R76-1)" do
    let(:certificate) do
      rsa = OpenSSL::PKey::RSA.new(2048)
      OpenSSL::X509::Certificate.new.tap do |cert|
        cert.version = 2
        cert.serial = 1
        cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=esxi.lan")
        cert.public_key = rsa.public_key
        cert.not_before = 1.hour.ago
        cert.not_after = 1.day.from_now
        cert.sign(rsa, OpenSSL::Digest.new("SHA256"))
      end
    end

    # As an operator saves a pin: the password typed again, since the pin is bound into its box (R73-1).
    def pin(value)
      Integration.transaction do
        Integration.for("vsphere").change!(settings: { server: "esxi.lan", user: "svc-console", certificate_sha256: value }, secret: vsphere_password, actor: operator)
      end
    end

    before { allow(Integrations::Http).to receive(:peer_certificate).with("esxi.lan", 443).and_return(certificate) }

    it "trusts only the pinned certificate, which Terraform verifies" do
      pin(Integrations::Http.fingerprint(certificate))
      run = plan
      described_class.perform_now(run.id)
      expect(run.reload.state).to eq("succeeded")
      env = calls.find { _1["args"].first == "plan" }["env"]
      expect(env["SSL_CERT_FILE"]).to end_with("/vsphere.pem")
    end

    it "sends nothing when the host's certificate isn't the pinned one" do
      pin("AB" * 32)
      run = plan
      described_class.perform_now(run.id)
      expect(lines(run).last).to start_with("Failed: esxi.lan's certificate (SHA-256 ")
      expect(lines(run).last).to end_with("isn't the pinned one: nothing was sent")
      expect(calls.map { _1["tool"] }).to eq(%w[git git])
    end

    it "fails when the certificate can't be read" do
      pin(Integrations::Http.fingerprint(certificate))
      allow(Integrations::Http).to receive(:peer_certificate).and_raise(Integrations::Http::Unreachable, "couldn't read esxi.lan's certificate (ECONNREFUSED)")
      run = plan
      described_class.perform_now(run.id)
      expect(lines(run).last).to eq("Failed: couldn't read esxi.lan's certificate (ECONNREFUSED)")
    end
  end

  it "sweeps the workspaces of ended runs, which a KILL left behind, keeping those still running (R76-4)" do
    ended = plan.tap { _1.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current) }
    live = plan.tap { _1.update_columns(state: "running") }
    [ ended.id, live.id, "junk" ].each { workspaces.join(_1.to_s).mkpath }
    workspaces.join("#{ended.id}/plan.json").write("{}")
    expect(described_class.sweep_workspaces!).to eq(2)
    expect(workspaces.children.map { _1.basename.to_s }).to contain_exactly(live.id.to_s)
    FileUtils.rm_rf(workspaces)
    expect(described_class.sweep_workspaces!).to eq(0)
  end

  it "runs terraform init under the plugin cache's lock" do
    locked = []
    allow_any_instance_of(File).to receive(:flock).and_wrap_original { |original, mode| locked << mode; original.call(mode) }
    described_class.perform_now(plan.id)
    expect(locked).to eq([ File::LOCK_EX | File::LOCK_NB ])
  end

  it "says it is alive while it waits for another run's init, and stops waiting once it was ended" do
    stub_const("#{described_class}::PLUGIN_CACHE_POLL", 0)
    tries = 0
    allow_any_instance_of(File).to receive(:flock) { (tries += 1) > 3 } # rubocop:disable RSpec/AnyInstance
    beats = 0
    allow_any_instance_of(Run).to receive(:beat!) { tries.between?(1, 3) ? (beats += 1) : true } # rubocop:disable RSpec/AnyInstance
    run = plan
    described_class.perform_now(run.id)
    expect([ run.reload.state, beats ]).to eq([ "succeeded", 3 ])

    allow_any_instance_of(File).to receive(:flock).and_return(false) # rubocop:disable RSpec/AnyInstance
    allow_any_instance_of(Run).to receive(:beat!) { |given| given.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current); false } # rubocop:disable RSpec/AnyInstance
    ended = plan
    described_class.perform_now(ended.id)
    expect(ended.reload.failure_reason).to eq("interrupted")
  end

  it "ends with what is missing and the hosts it needs, when a provider isn't on this worker and can't be fetched" do
    missing = Runs::TerraformProviders::Provider.new(address: "registry.terraform.io/hashicorp/vsphere", version: "2.12.0", hashes: [ "zh:#{'0' * 64}" ])
    allow_any_instance_of(Runs::TerraformProviders).to receive(:locked).and_return([ missing ]) # rubocop:disable RSpec/AnyInstance
    run = plan
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(lines(run)).to include("This worker doesn't have hashicorp/vsphere 2.12.0 yet: fetching.")
    expect(lines(run).last).to eq("Failed: this worker doesn't have hashicorp/vsphere 2.12.0 yet, and couldn't fetch it: see the log. If it couldn't connect, it needs outbound rules to " \
                                  "registry.terraform.io, releases.hashicorp.com (443). Nothing was run")
  end

  # VOLUME-DISKS part 3: no VM reports an unattached volume's size, and state isn't trusted for it, so the datastore's
  # browser reads it (Datastore.Browse); best effort.
  it "reads each unattached volume's real size from the datastore, and says so when it can't" do
    allow_any_instance_of(Runs::VolumeSync).to receive(:call) # rubocop:disable RSpec/AnyInstance
    made = ->(name, **rest) { Volume.create!(tenant: "legacy/fleet", address: "vsphere_virtual_disk.web-old_#{name}", path: "volumes/web-old/#{name}.vmdk", name:, observed_at: Time.current, declared_gb: 50, **rest) }
    data = made.("data")
    logs = made.("logs", real_gb: 3)
    made.("other", instance_name: "web-1", removed_at: Time.current)
    guest = instance_double(VsphereGuestinfo)
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
    denied = VsphereGuestinfo::Error.new("the host's task failed: NoPermission")
    allow(guest).to receive(:file_disk_gbs).and_return("volumes/web-old/data.vmdk" => 80, "volumes/web-old/logs.vmdk" => nil)
    run = plan
    described_class.perform_now(run.id)
    expect([ data.reload.real_gb, logs.reload.real_gb ]).to eq([ 80, nil ])
    expect(lines(run)).to include("Read 2 unattached volumes' sizes from the datastore.")
    expect(guest).to have_received(:file_disk_gbs).with(%w[volumes/web-old/data.vmdk volumes/web-old/logs.vmdk]).once # signed in once
    expect(VsphereGuestinfo).to have_received(:new).with(settings: hash_including("server" => "esxi.lan"), password: vsphere_password, beat: kind_of(Proc))
    logs.update!(real_gb: 3)
    allow(guest).to receive(:file_disk_gbs).and_return("volumes/web-old/data.vmdk" => denied, "volumes/web-old/logs.vmdk" => 4)
    partly = plan
    described_class.perform_now(partly.id)
    expect([ data.reload.real_gb, logs.reload.real_gb ]).to eq([ 80, 4 ]) # one that fails doesn't stop the others
    expect(lines(partly)).to include("Read 1 unattached volume's size from the datastore.", "Couldn't read volumes/web-old/data.vmdk's size from vSphere (the host's task failed: NoPermission).")
    allow(guest).to receive(:file_disk_gbs).and_raise(VsphereGuestinfo::Error, "the host answered HTTP 500: NoPermission")
    again = plan
    described_class.perform_now(again.id)
    expect(again.reload.state).to eq("succeeded")
    expect(lines(again)).to include("Couldn't read unattached volumes' sizes from vSphere (the host answered HTTP 500: NoPermission): check that the vSphere account has Datastore > Browse datastore.")
    Volume.unattached.update_all(removed_at: Time.current)
    third = plan
    described_class.perform_now(third.id)
    expect(lines(third).grep(/unattached/)).to be_empty
  end

  # The provider never reads an attached volume's size, so a grow that failed would show nowhere.
  it "reads each attached volume's real size through its VM, so one state records wrongly shows, and none when there is no answer" do
    allow_any_instance_of(Runs::VolumeSync).to receive(:call) # rubocop:disable RSpec/AnyInstance
    made = ->(name, **rest) { Volume.create!(tenant: "legacy/fleet", address: "vsphere_virtual_disk.web-1_#{name}", path: "volumes/web-1/#{name}.vmdk", name:, instance_name: "web-1", observed_at: Time.current, declared_gb: 50, recorded_gb: 50, **rest) }
    failed, zero, gone, unread = %w[failed zero gone unread].map { made.(_1, attached_to: "web-1") }
    waiting = made.("waiting") # declared, not applied yet: on no VM
    guest = instance_double(VsphereGuestinfo)
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
    allow(guest).to receive(:attached_disk_gb) do |vm, path|
      raise VsphereGuestinfo::Error, "the host answered HTTP 500" if path == unread.path

      vm == "web-1" ? { failed.path => 40, zero.path => 0 }[path] : raise("no such VM")
    end
    run = plan
    described_class.perform_now(run.id)
    expect([ failed, zero, gone, unread, waiting ].map { _1.reload.real_gb }).to eq([ 40, nil, nil, nil, nil ])
    expect([ failed, zero, gone, unread, waiting ].map(&:stale?)).to eq([ true, false, false, false, false ])
    expect(guest).to have_received(:attached_disk_gb).exactly(4).times
    expect(lines(run)).to include("Couldn't read volumes/web-1/unread.vmdk's size from vSphere (the host answered HTTP 500).", "Read 3 attached volumes' sizes from vSphere.")
  end

  # A Grow left its instance off, so its filesystem waits (owner, 2026-12-21): the first plan that sees the instance
  # running starts the volumes run, once.
  describe "a Grow whose filesystem waited" do
    before do
      allow_any_instance_of(Runs::VolumeSync).to receive(:call) # rubocop:disable RSpec/AnyInstance
      allow_any_instance_of(described_class).to receive(:read_volume_sizes) # rubocop:disable RSpec/AnyInstance
    end

    def ungrown(name, volume, root: "legacy/fleet", attached_to: name, tenant: "legacy/fleet")
      path = "volumes/#{name}/#{volume}.vmdk"
      Volume.create!(tenant:, address: "vsphere_virtual_disk.#{name}_#{volume}", path:, name: volume, instance_name: attached_to, observed_at: Time.current) if attached_to != :gone
      change = ChangeRequest.new(root:, title: "Grow volume #{volume} on #{name}", kind: "volume_grow", state: "applied", volume_path: path,
                                 target_path: "tf-config/projects/fleet/instance_#{name}.tf", filesystem_ungrown_at: Time.current, files: [], **ChangeRequest.requested_by(operator))
      change.save!(validate: false)
      change
    end

    def open_change(name, kind)
      change = ChangeRequest.new(root: "legacy/fleet", title: "#{kind} on #{name}", kind:, state: "waiting_for_approval", target_path: "tf-config/projects/fleet/instance_#{name}.tf",
                                 volume_path: ("volumes/#{name}/other.vmdk" if ChangeRequest::VOLUME_CHANGE_KINDS.include?(kind)), files: [], **ChangeRequest.requested_by(operator))
      change.save!(validate: false)
      change
    end

    def plan!
      run = plan
      described_class.perform_now(run.id)
      run
    end

    it "starts the volumes run once when its instance is running again" do
      data = ungrown("fleet", "data")
      logs = ungrown("fleet", "logs")
      off = ungrown("sandbox", "data")
      run = plan!
      expect(lines(run)).to include("fleet is running again: started the volumes step, which grows volumes/fleet/data.vmdk's filesystem.",
                                    "fleet is running again: a volumes run is already on its way for the volumes step, which grows volumes/fleet/logs.vmdk's filesystem.")
      expect(Run.where(job_type: "volumes").pluck(:parameters)).to eq([ { "tenant" => "legacy/fleet", "instance" => "fleet" } ])
      expect([ data.reload, logs.reload ].map(&:filesystem_auto_started_at)).to all(be_present)
      expect(off.reload.filesystem_auto_started_at).to be_nil # sandbox is off: it waits
      Run.where(job_type: "volumes").update_all(state: "failed", failure_reason: "exit_status")
      expect(lines(plan!).grep(/running again/)).to be_empty # once: a failure leaves Disks' Grow filesystem
      expect(Run.where(job_type: "volumes").count).to eq(1)
    end

    # Review of #358: a Delete may have unmounted its volume, or a Grow be shutting the instance down.
    it "waits while another volume change is open on the instance, leaving the once unspent, but not for the Grow's own" do
      data = ungrown("fleet", "data")
      [ *ChangeRequest::VOLUME_KINDS, "volume_delete" ].each do |kind|
        open = open_change("fleet", kind)
        expect(lines(plan!)).to include("fleet is running again, but change ##{open.id} (#{kind} on fleet) is open on it: a plan once it is done starts the volumes step, " \
                                        "which grows volumes/fleet/data.vmdk's filesystem.")
        open.update_columns(state: "applied")
      end
      second = open_change("fleet", "volume_grow") # a second Grow while the volume is marked
      plan!
      expect([ Run.where(job_type: "volumes").count, data.reload.filesystem_auto_started_at ]).to eq([ 0, nil ])
      second.update_columns(state: "rejected")
      data.update_columns(state: "failed", merge_sha: "c" * 40) # a Grow the worker couldn't power its instance on after: pending itself
      expect(lines(plan!)).to include("fleet is running again: started the volumes step, which grows volumes/fleet/data.vmdk's filesystem.")
      expect(data.reload.filesystem_auto_started_at).to be_present
    end

    # Review of #359: a rebuild's own volumes run comes first.
    it "waits while a rebuild holds the instance, leaving the once unspent" do
      data = ungrown("fleet", "data")
      allow(RebuildRequest).to receive(:busy_refusal).and_return("fleet is being rebuilt: run it once its services are applied again.")
      expect(lines(plan!)).to include("fleet is running again, but a rebuild holds it: a plan once it is done starts the volumes step, which grows volumes/fleet/data.vmdk's filesystem.")
      expect([ Run.where(job_type: "volumes").count, data.reload.filesystem_auto_started_at ]).to eq([ 0, nil ])
    end

    it "waits while maintenance is switched on the instance's tunnel, too" do
      ungrown("fleet", "data")
      Run.create!(job_type: "maintenance", state: "running", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "instance" => "fleet", "app" => "web-1", "turn" => "on" }, **Run.starter_columns(operator))
      expect(lines(plan!)).to include(start_with("fleet is running again, but a switch of maintenance holds it: a plan once it is done starts the volumes step"))
      expect(Run.where(job_type: "volumes")).to be_empty
    end

    it "starts nothing, and leaves the once unspent, when the volumes run can't be started" do
      data = ungrown("fleet", "data")
      allow(Runs).to receive(:mount_volumes!).and_raise(ActiveRecord::ConnectionTimeoutError)
      expect(lines(plan!)).to include("Couldn't start the volumes step on fleet (ConnectionTimeoutError): the next plan tries again, or Grow filesystem on its Disks tab starts it.")
      expect(data.reload.filesystem_auto_started_at).to be_nil
    end

    # Review of #358: the volume's instance now, by its path, not the Grow's.
    it "follows the volume to the instance it is attached to now, and drops the mark of one retired, deleted or moved off" do
      elsewhere = ungrown("sandbox", "data", attached_to: "fleet") # attached to fleet since
      retired = ungrown("old", "data", attached_to: nil)
      deleted = ungrown("gone", "data", attached_to: :gone)
      moved = ungrown("web", "data", root: "web", attached_to: "fleet") # a tenant move: its Grow's root is the old one, its volume's this
      moved_on = ungrown("api", "data", attached_to: nil)
      Volume.where(path: moved_on.volume_path).update_all(tenant: "other", instance_name: "api") # moved to another root: its plan's
      run = plan!
      expect(lines(run)).to include("fleet is running again: started the volumes step, which grows volumes/sandbox/data.vmdk's filesystem.",
                                    "fleet is running again: a volumes run is already on its way for the volumes step, which grows volumes/web/data.vmdk's filesystem.",
                                    "volumes/old/data.vmdk is attached to no instance now: change ##{retired.id} no longer waits to grow its filesystem.",
                                    "volumes/gone/data.vmdk is gone now: change ##{deleted.id} no longer waits to grow its filesystem.")
      expect([ elsewhere, moved ].map { _1.reload.filesystem_auto_started_at }).to all(be_present)
      expect([ retired, deleted ].map { _1.reload.filesystem_ungrown_at }).to eq([ nil, nil ])
      expect(moved_on.reload).to have_attributes(filesystem_ungrown_at: be_present, filesystem_auto_started_at: nil)
    end
  end

  it "succeeds with no changes, and fails on a plan error, a root main doesn't have, or a plan with no JSON" do
    fake.join("plan_exit").write("0")
    expect { described_class.perform_now(plan.id) }.to change { Run.where(state: "succeeded").count }.by(1)
    fake.join("plan_exit").write("1")
    failed = plan
    described_class.perform_now(failed.id)
    expect(failed.reload).to have_attributes(state: "failed", failure_reason: "exit_status", exit_status: 1)
    fake.join("plan_exit").write("2")
    missing = plan("legacy/platform")
    described_class.perform_now(missing.id)
    expect(lines(missing).last).to eq("Failed: the repository has no root platform (Legacy) (tf-config/projects/platform)")
    fake.join("plan.json").write("not json")
    broken = plan
    described_class.perform_now(broken.id)
    expect(lines(broken).last).to eq("Failed: terraform show gave no JSON plan")
    expect(workspaces.children.map(&:basename).map(&:to_s)).to eq([ "plugins" ])
  end

  it "fails at once, running nothing, when an integration it needs isn't set up or can't be opened" do
    Integration.for("cloudflare").update_columns(credential_box: nil, credential_set_at: nil)
    run = plan
    described_class.perform_now(run.id)
    expect(lines(run)).to eq([ "Failed: Cloudflare is not set up in Settings, Integrations" ])
    expect(fake.join("calls")).not_to exist
    Integration.for("cloudflare").update_columns(credential_box: CredentialBox.seal("x" * 10, context: "integration:github"), credential_set_at: Time.current)
    run = plan
    described_class.perform_now(run.id)
    expect(lines(run)).to eq([ "Failed: a saved credential can't be opened by this worker: test the integrations in Settings" ])
  end

  it "opens a state bucket integration saved before TENANT-CREATE, holding prefix and no prefixes" do
    state = Integration.for("state_bucket")
    state.update_columns(settings: { "bucket" => "tf-state-example", "prefix" => "projects/" })
    run = plan
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "succeeded")
    expect(calls.find { _1["args"].first == "plan" }["env"]).to include("GOOGLE_CREDENTIALS" => key)
  end

  it "fails when git gives no commit" do
    fake.join("git").write(fake.join("git").read.sub(%(echo "#{'a' * 40}"), "echo nope"))
    run = plan
    described_class.perform_now(run.id)
    expect(lines(run).last).to eq("Failed: git gave no commit for HEAD")
  end
end
