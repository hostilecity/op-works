# Stand-ins for git and terraform on the tool path, for the jobs that run them (P2-APPROVE-APPLY): each records its
# arguments, folder and environment as a JSON line in calls, and answers as the files in fake say. No real repository,
# state bucket or vSphere is reached; GitHub's API, and the GitHub App's tokens, are stubbed with WebMock.
RSpec.shared_context "terraform stand-ins" do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:main_sha) { "a" * 40 }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def tool_calls(tool, verb = nil) = calls.select { _1["tool"] == tool && (verb.nil? || _1["args"].first == verb) }

  def lines(run) = run.log_lines.pluck(:text)

  def answer(name, value) = fake.join(name).write(value)

  def plan_json(json) = answer("plan.json", json.to_json)

  # plan_fleet.json with name's VM planned as action, so a change's own instance is in its plan (review R91-2): "create"
  # renames newbox, the fixture's new VM; "update", "delete" and "replace" add a VM that exists.
  def fleet_plan_with(name, action)
    json = JSON.parse(file_fixture("plan_fleet.json").read)
    address = "module.#{name}"
    if action == "create"
      calls = json.dig("configuration", "root_module", "module_calls")
      calls[name] = calls.delete("newbox")
      json["resource_changes"].each { |change| change.merge!("address" => change["address"].sub("module.newbox", address), "module_address" => address) if change["module_address"] == "module.newbox" }
      return json
    end

    json.dig("configuration", "root_module", "module_calls")[name] = { "source" => "../../modules/vm" } unless action == "delete"
    before = { "num_cpus" => 1, "memory" => 2048 }
    json["prior_state"]["values"]["root_module"]["child_modules"] << { "address" => address, "resources" => [ { "mode" => "managed", "type" => "vsphere_virtual_machine", "values" => before } ] }
    actions = { "update" => [ "update" ], "delete" => [ "delete" ], "replace" => %w[delete create] }.fetch(action)
    json["resource_changes"] << { "address" => "#{address}.vsphere_virtual_machine.this", "module_address" => address, "mode" => "managed", "type" => "vsphere_virtual_machine",
                                  "change" => { "actions" => actions, "before" => before, "after" => action == "delete" ? nil : before.merge("num_cpus" => 2) } }
    json
  end

  before do
    {
      "vsphere" => [ { server: "esxi.lan", user: "svc-console" }, "vsphere-#{'p' * 20}" ],
      "state_bucket" => [ { bucket: "tf-state-example", prefixes: "projects/, tenants/" },
                          { type: "service_account", private_key_id: "0123456789abcdef0123456789abcdef01234567", private_key: BackupBundle.rsa("state").to_pem,
                            client_email: "state@example.iam.gserviceaccount.com" }.to_json ]
    }.each { |provider, (settings, secret)| Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) } }
    cloudflare_checked!("example.net")
    vm_access!
    # Cloudflare has no record of a requested instance's name, unless an example says so (Runs::CloudflareRecords).
    stub_request(:get, %r{\Ahttps://api\.cloudflare\.com/client/v4/zones/\h{32}/dns_records\?name=}).to_return(status: 200, body: { result: [] }.to_json, headers: { "Content-Type" => "application/json" })
    infrastructure_app!(actor: operator)
    FileUtils.cp(file_fixture("plan_fleet.json"), fake.join("plan.json"))
    answer("plan_exit", "2")
    answer("head", main_sha) # what HEAD is after clone; a commit writes the next one
    answer("next_head", "b" * 40)
    answer("parent", main_sha) # the merge commit's first parent
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    fake.join("git").write(<<~SH)
      #!/bin/sh
      FAKE_CALLS="#{fake}/calls"; export FAKE_CALLS
      #{record}
      for last; do :; done
      case "$1" in
        clone) mkdir -p "$last/tf-config/projects/fleet" "$last/tf-config/projects/shadetree" && cp -R "#{fake}/files/." "$last/" 2>/dev/null; echo "Cloning into '$last'..." ;;
        rev-parse) case "$3" in HEAD*) cat "#{fake}/head" ;; FETCH_HEAD^1*) cat "#{fake}/parent" ;; FETCH_HEAD*) cat "#{fake}/fetch_head" ;; *^1*) cat "#{fake}/parent" ;; esac ;;
        checkout) case "$*" in *FETCH_HEAD*) [ -f "#{fake}/branch_head" ] && cp "#{fake}/branch_head" "#{fake}/head" ;; esac; true ;;
        diff) [ -f "#{fake}/diff" ] && tr '\\n' '\\0' < "#{fake}/diff"; true ;; # the watched files that main changed since the approval: none, unless a spec says so
        commit) cp "#{fake}/next_head" "#{fake}/head" ;;
        fetch) [ "$last" = main ] && [ -d "#{fake}/latest" ] && cp -R "#{fake}/latest/." .; true ;; # main as it is by then
        push) [ -f "#{fake}/push_fails" ] && { echo "rejected" >&2; exit 1; }; echo "pushed" ;;
      esac
    SH
    fake.join("terraform").write(<<~SH)
      #!/bin/sh
      FAKE_CALLS="#{fake}/calls"; export FAKE_CALLS
      #{record}
      case "$1" in
        init) echo "Terraform has been successfully initialized!" ;;
        plan) echo "Plan: 2 to add, 0 to change, 0 to destroy. ${TF_VAR_fleet_token_stg_fleet:-}"; exit "$(cat "#{fake}/plan_exit")" ;;
        show) cat "#{fake}/plan.json" ;;
        apply) [ -f "#{fake}/apply_fails" ] && exit 1; echo "Apply complete! Resources: 2 added, 0 changed, 0 destroyed." ;;
        destroy) [ -f "#{fake}/destroy_fails" ] && exit 1; echo "Destroy complete! Resources: 1 destroyed." ;;
        state) if [ -f "#{fake}/state.json" ]; then cat "#{fake}/state.json"; fi ;;
      esac
    SH
    FileUtils.chmod(0o755, [ fake.join("git"), fake.join("terraform") ])
    FileUtils.mkdir_p(fake.join("files/tf-config/generated"))
    fake.join("files", Generated::PersonalKeysFile::PATH).write(personal_keys_file)
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    # Every provider is on this worker already: a generated lock file has real packages' hashes, which no stand-in has.
    allow_any_instance_of(Runs::TerraformProviders).to receive(:locked).and_return([]) # rubocop:disable RSpec/AnyInstance
    [ Runs::PlanJob, Runs::ProposeJob, Runs::ApplyJob ].each do |job|
      stub_const("#{job}::WORKSPACES", -> { workspaces })
      stub_const("#{job}::PLUGIN_CACHE", -> { workspaces.join("plugins") })
      stub_const("#{job}::PROVIDER_PACKAGES", -> { workspaces.join("packages") })
    end
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }
end
