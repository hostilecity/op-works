require "rails_helper"

# The fleet agent as a service (FLEET-AGENT-SERVICE, FR-1.3, FR-4.1; ADR 0008 and 0015 as amended), against stand-ins for
# git and Ansible and Fleet Security's operator API, stubbed. The worker pre-registers the VM's host when it applies the
# agent, stores its id on the instance before the token is used, and gives the token to the play's environment alone;
# a Remove plays the uninstall before the services and retires the host by that id. Nothing is ever stored of the token.
RSpec.describe "The fleet agent as a service" do
  include_context "terraform stand-ins"

  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:file) { Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services: { "fleet_agent" => { "version" => "0.2.0" } }, catalog:) }
  let(:bare) { Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services: { "docker" => {} }, catalog:) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:credential) { "svc_#{'a' * 20}.#{'s' * 43}" }
  let(:api) { "https://fleet.example.lan/api/operator/v1" }
  let(:fleet_token) { "enroll_#{'t' * 40}" }
  let(:host_name) { "stg-shadetree-vm.hostilecity.net" }
  let!(:instance) { Instance.create!(tenant: "legacy/shadetree", name: "stg-shadetree", address: "module.stg-shadetree", in_git: true, in_state: true) }
  let!(:checks) { stub_ci(ci_passed) }

  def fingerprint(content) = Runs::ServicesPlan.for(content, File.read(fake.join("head")).strip, nil).fingerprint

  def recap(changed: 0, failed: 0) = answer("recap", "#{host_name} : ok=9 changed=#{changed} unreachable=0 failed=#{failed} skipped=0")

  def json(body, status: 200) = { status:, body: body.to_json, headers: { "Content-Type" => "application/json" } }

  def host(id, state:, managed: true, liveness: nil, last_seen_at: nil)
    { id:, name: "stg-shadetree", hostname: "stg-shadetree", enrollment_state: state, liveness:, agent_version: nil, first_seen_at: nil, last_seen_at:, tags: [],
      managed:, distribution: nil }
  end

  def issued(id) = json({ host: host(id, state: "pending"), enrollment_token: { token: fleet_token, expires_at: 1.day.from_now.utc.iso8601 } }, status: 201)

  def reads(id, **attributes) = stub_request(:get, "#{api}/hosts/#{id}").to_return(json({ host: host(id, **attributes) }))

  def preregisters = stub_request(:post, "#{api}/hosts").with(headers: { "Authorization" => "Bearer #{credential}" })

  def main_has(content)
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/shadetree"))
    fake.join("files", file.path).write(content)
  end

  def playbooks = tool_calls("ansible-playbook").map { _1["args"].first }

  # An approved services change of stg-shadetree's file, its apply run done.
  def apply!(services, uninstall: nil, content: Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services:, catalog:).content)
    main_has(content)
    values = { "name" => "stg-shadetree", "services" => services, "uninstall" => uninstall }.compact
    change = ChangeRequest.create!(root: "legacy/shadetree", title: "Services on stg-shadetree", kind: "services", state: "waiting_for_approval", plan_hash: fingerprint(content),
                                   head_sha: "b" * 40, base_sha: main_sha, pr_number: 42, branch: "console/change-1", files: [ { "services" => values } ],
                                   **ChangeRequest.requested_by(operator))
    change.approve!(actor: operator, plan_hash: change.plan_hash)
    Runs::ServiceApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  # The job's fleet_env alone, as an apply would call it, for the cases an apply reaches the same way.
  def env_for(content = file.content, rebuilt: nil)
    run = Runs.start!(job_type: "service_check", parameters: { tenant: "legacy/shadetree", instance: "stg-shadetree" }, actor: operator)
    job = Runs::ServiceInstallJob.new # a services apply writes to its change around it, which this has none of
    job.instance_variable_set(:@run, run)
    job.send(:fleet_secrets)
    @run = run
    job.send(:fleet_env, RunLog.new(run), "legacy/shadetree", "stg-shadetree", content, rebuilt:)
  end

  def fleet_cmdb! = Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan", dashboard_url: "https://fleet.example.com" }, secret: credential, actor: operator) }

  before do
    StoredCatalog.record!(catalog:, commit_sha: main_sha)
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: ssh_key, actor: operator) }
    fleet_cmdb!
    FileUtils.mkdir_p(fake.join("files/ansible"))
    answer("inventory.json", { "_meta" => { "hostvars" => { host_name => { "instance_tenant" => "legacy/shadetree", "instance_name" => "stg-shadetree" } } } }.to_json)
    recap
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    { "ansible-inventory" => %(cat "#{fake}/inventory.json"),
      # recap_main, when there, is playbook.yml's alone: the uninstall finished, the services didn't. report, when there,
      # is what the play printed before its recap.
      "ansible-playbook" => %(cat "#{fake}/report" 2>/dev/null; echo "PLAY RECAP ****"; if [ "$1" = playbook.yml ] && [ -f "#{fake}/recap_main" ]; then cat "#{fake}/recap_main"; else cat "#{fake}/recap"; fi; echo) }.each do |tool, body|
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    [ Runs::ServiceProposeJob, Runs::ServiceApplyJob, Runs::ServiceCheckJob ].each do |job|
      stub_const("#{job}::WORKSPACES", -> { workspaces })
      stub_const("#{job}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    end
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
    answer("head", "c" * 40) # main after the merge
    stub_fleet_releases # the releases Fleet Security offers: the file's 0.2.0 among them
  end

  it "pre-registers a VM with no host, stores its id before the token is used, gives the token to the play alone, and reads whether it is online" do
    registration = preregisters.with(body: { name: "stg-shadetree", hostname: "stg-shadetree", description: "Installed by the Homelab Cloud console (tenant shadetree (Legacy))." }.to_json)
                               .to_return(issued(245))
    reads(245, state: "active", liveness: "online")
    change = apply!({ "fleet_agent" => { "version" => "0.2.0" } })
    expect(change.state).to eq("applied")
    expect(registration).to have_been_made.once
    expect(instance.reload).to have_attributes(fleet_host_id: 245, fleet_liveness: "online", fleet_read_at: be_present)
    play = tool_calls("ansible-playbook").sole
    expect(play["env"]).to include("OP_WORKS_FLEET_TOKEN" => fleet_token, "OP_WORKS_FLEET_SERVER" => "https://fleet.example.lan")
    expect(play["args"].join(" ")).not_to include(fleet_token) # never on a command line
    log = lines(change.apply_run).join("\n")
    expect(log).to include("Fleet Security host #245 is pending; its one-time token goes to this run alone")
    expect(log).not_to include(fleet_token, credential)
    expect(change.attributes.to_json + instance.attributes.to_json + AuditEvent.all.to_json).not_to include(fleet_token) # nothing keeps it
  end

  it "records that it touched something before the host is pre-registered" do
    recorded = nil
    preregisters.to_return do
      recorded = ChangeRequest.last.touched_at
      { status: 500, body: "{}" }
    end
    change = apply!({ "fleet_agent" => { "version" => "0.2.0" } })
    expect(change.state).to eq("failed")
    expect(tool_calls("ansible-playbook")).to be_empty
    expect(recorded).to be_present
    expect(change).not_to be_untouched
  end

  it "asks for no token when Fleet Security has the stored host enrolled, a new one when it is pending, and a new host when it is gone" do
    instance.update!(fleet_host_id: 245)
    reads(245, state: "active", liveness: "online")
    expect(env_for).to eq("OP_WORKS_FLEET_SERVER" => "https://fleet.example.lan", "OP_WORKS_FLEET_HOST_ID" => "245") # which host to retire, if the agent isn't there
    expect(lines(@run)).to include("Fleet Security has stg-shadetree's host #245 enrolled: no token is needed, and an agent that runs is left as it is.")

    # Offline is a warning, never a refusal: an agent installed but down is left as it is, and the apply goes on.
    reads(245, state: "active", liveness: "offline")
    expect(env_for).to eq("OP_WORKS_FLEET_SERVER" => "https://fleet.example.lan", "OP_WORKS_FLEET_HOST_ID" => "245")
    expect(lines(@run)).to include("Warning: Fleet Security has host #245 offline: if its agent is installed, it is left as it is; if not, the play says to retire #245 in Fleet Security first.")

    reads(245, state: "pending")
    renewal = stub_request(:post, "#{api}/hosts/245/enrollment_token").to_return(issued(245))
    expect(env_for).to include("OP_WORKS_FLEET_TOKEN" => fleet_token)
    expect(renewal).to have_been_made.once

    stub_request(:get, "#{api}/hosts/245").to_return(json({ error: { code: "not_found" } }, status: 404))
    preregisters.to_return(issued(300))
    expect(env_for).to include("OP_WORKS_FLEET_TOKEN" => fleet_token)
    expect(instance.reload.fleet_host_id).to eq(300)

    reads(300, state: "retired")
    preregisters.to_return(issued(301))
    env_for
    expect(instance.reload.fleet_host_id).to eq(301)

    stub_request(:get, "#{api}/hosts/301").to_return(json({ error: { code: "unauthorized" } }, status: 401))
    expect { env_for }.to raise_error(Runs::Failure) { expect([ _1.reason, _1.message ]).to eq([ "error", Runs::FleetCmdbWork.explain(Integrations::FleetCmdb::Refused.new(status: 401, code: "unauthorized")) ]) }
  end

  # A rebuilt instance keeps its host (VOLUME-REBUILD; owner, 2026-12-21): hosts:reenroll, ADR 0015 as amended.
  it "re-enrolls a rebuilt instance's host while its agent is the replaced machine's, and leaves one seen since" do
    instance.update!(fleet_host_id: 245)
    rebuilt = ChangeRequest.new(kind: "rebuild", rebuild_identity: { "recorded_at" => 1.hour.ago.utc.iso8601 })
    reenroll = stub_request(:post, "#{api}/hosts/245/reenroll").with(body: "{}", headers: { "Authorization" => "Bearer #{credential}" }).to_return(issued(245))
    [ 2.hours.ago.utc.iso8601, nil ].each do |seen|
      reads(245, state: "active", liveness: "offline", last_seen_at: seen)
      expect(env_for(rebuilt:)).to include("OP_WORKS_FLEET_TOKEN" => fleet_token)
    end
    expect(reenroll).to have_been_made.twice
    expect(lines(@run)).to include("Fleet Security has stg-shadetree's host #245 enrolled with the agent of the instance the rebuild replaced: re-enrolling it, " \
                                   "so the new instance's agent keeps the host.")
    expect(instance.reload.fleet_host_id).to eq(245)

    # Seen since the rebuild: the new instance's agent, enrolled by an earlier install. As is an install with no record.
    reads(245, state: "active", liveness: "online", last_seen_at: Time.current.utc.iso8601)
    expect(env_for(rebuilt:)).to eq("OP_WORKS_FLEET_SERVER" => "https://fleet.example.lan", "OP_WORKS_FLEET_HOST_ID" => "245")
    reads(245, state: "active", last_seen_at: 2.hours.ago.utc.iso8601)
    [ ChangeRequest.new(kind: "rebuild"), ChangeRequest.new(kind: "rebuild", rebuild_identity: { "recorded_at" => "not a time" }), nil ].each do |other|
      expect(env_for(rebuilt: other)).to eq("OP_WORKS_FLEET_SERVER" => "https://fleet.example.lan", "OP_WORKS_FLEET_HOST_ID" => "245")
    end
    expect(reenroll).to have_been_made.twice

    # Pre-registered with an earlier credential (review of #359): Fleet Security shows it, but re-enrolls only its own.
    reads(245, state: "active", last_seen_at: 2.hours.ago.utc.iso8601)
    reenroll.to_return(json({ error: { code: "not_found" } }, status: 404))
    expect { env_for(rebuilt:) }.to raise_error(Runs::Failure) do
      expect([ _1.reason, _1.message ]).to eq([ "refused", "Fleet Security's host #245 for stg-shadetree wasn't pre-registered with the console's current service credential, but with an earlier " \
                                                           "one or by hand, so the console can't re-enroll it: retire host #245 in Fleet Security, then Retry, which pre-registers a new one" ])
    end
    reenroll.to_return(json({ error: { code: "host_not_active" } }, status: 409)) # changed since it was read
    expect { env_for(rebuilt:) }.to raise_error(Runs::Failure, "Fleet Security answered HTTP 409 (host_not_active)")

    # A re-enrollment whose token was never redeemed: Fleet Security gives no second token.
    reads(245, state: "pending")
    stub_request(:post, "#{api}/hosts/245/enrollment_token").to_return(json({ error: { code: "host_enrolled" } }, status: 409))
    expect { env_for(rebuilt:) }.to raise_error(Runs::Failure, /waiting for a token that was never redeemed. To keep the host and its history, use Re-enroll, Issue one-time token on it.*Or retire the host in Fleet Security, then Retry/)
    # The operator enrolled the new instance's agent with a token from Fleet Security's dashboard: Retry leaves it as it is.
    reads(245, state: "active", liveness: "online", last_seen_at: 1.minute.ago.utc.iso8601)
    expect(env_for(rebuilt:)).to eq("OP_WORKS_FLEET_SERVER" => "https://fleet.example.lan", "OP_WORKS_FLEET_HOST_ID" => "245")
    expect(instance.reload.fleet_host_id).to eq(245)
  end

  it "uses a name Fleet Security has already only when it is the console's pending host and no other VM's" do
    exists = ->(id) { preregisters.to_return(json({ error: { code: "host_exists", host_id: id } }, status: 409)) }
    exists.(245)
    Instance.create!(tenant: "legacy/fleet", name: "other", address: "module.other", in_git: true, in_state: true, fleet_host_id: 245)
    expect { env_for }.to raise_error(Runs::Failure, "Fleet Security's host #245 is other's, in fleet (Legacy): nothing was taken from it. Retire it in Fleet Security, or check other")

    # INSTANCE-RENAME: one that had this name has its host under it until the owner renames that there, so never "retire it".
    renamed = ChangeRequest.new(root: "legacy/fleet", kind: "rename", title: "x", state: "applied", renamed_from: "stg-shadetree", rename_step: "done", target_path: "tf-config/projects/fleet/instance_other.tf", files: [],
                                **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
    expect { env_for }.to raise_error(Runs::Failure, "Fleet Security's host #245 is other's, which was renamed: rename the host to other in Fleet Security, don't retire it. Then apply again")
    exists.(246)
    reads(246, state: "active")
    expect { env_for }.to raise_error(Runs::Failure, "Fleet Security's host #246 is named stg-shadetree, which other was before its rename. If it is other's, rename the host to other in Fleet Security, don't retire it. Then apply again")
    renamed.destroy!

    exists.(246)
    reads(246, state: "active", liveness: "offline")
    expect(env_for).to include("OP_WORKS_FLEET_HOST_ID" => "246")
    expect(lines(@run).join).to include("Warning: Fleet Security has host #246 offline")
    reads(246, state: "active")
    expect(env_for).to eq("OP_WORKS_FLEET_SERVER" => "https://fleet.example.lan", "OP_WORKS_FLEET_HOST_ID" => "246")
    expect(lines(@run).join).to include("Fleet Security has an enrolled host named stg-shadetree (#246) that the console didn't record for this instance")
    expect(instance.reload.fleet_host_id).to be_nil # not taken for this VM's: Remove can't retire it

    reads(246, state: "pending", managed: false)
    expect { env_for }.to raise_error(Runs::Failure, /already has a host named stg-shadetree \(#246, pending\) that the console can't use/)

    reads(246, state: "pending")
    stub_request(:post, "#{api}/hosts/246/enrollment_token").to_return(issued(246))
    expect(env_for).to include("OP_WORKS_FLEET_TOKEN" => fleet_token)
    expect(instance.reload.fleet_host_id).to eq(246)
  end

  # Review of #337: an install that can't run pre-registers nothing, so no pending host is left behind in Fleet Security.
  it "refuses before pre-registering a file with no release, or one Fleet Security doesn't offer, unless Fleet Security has the host enrolled" do
    registration = preregisters.to_return(issued(245))
    lookup = stub_request(:get, "#{api}/hosts?hostname=stg-shadetree").to_return(json({ hosts: [] }))
    unversioned = Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services: { "fleet_agent" => {} }, catalog:).content
    expect { env_for(unversioned) }.to raise_error(Runs::Failure) do
      expect([ _1.reason, _1.message ]).to eq([ "refused", "stg-shadetree's services file names no fleet agent release (it was written before the release was chosen at install), " \
                                                           "and Fleet Security has no enrolled host for it: remove the fleet agent and install it again, which offers Fleet Security's releases. " \
                                                           "Nothing was pre-registered in Fleet Security" ])
    end
    old = Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services: { "fleet_agent" => { "version" => "0.0.9" } }, catalog:).content
    expect { env_for(old) }.to raise_error(Runs::Failure, "fleet agent 0.0.9 isn't a release Fleet Security offers for stg-shadetree any more (0.3.0, 0.2.0, 0.1.1): " \
                                                          "remove the fleet agent and install it again. Nothing was pre-registered in Fleet Security")
    stub_request(:get, Integrations::FleetReleases::TAGS).to_return(status: 500, body: "{}")
    expect { env_for }.to raise_error(Runs::Failure, "Fleet Security's agent releases can't be read, so fleet agent 0.2.0 can't be checked: GitHub answered HTTP 500 for " \
                                                     "hostilecity/fleet-security's release tags. Apply again. Nothing was pre-registered in Fleet Security")
    expect(registration).not_to have_been_made
    expect(lookup).to have_been_made.times(3)

    # Enrolled already, by hand under its name or by the console under its stored id: the role leaves the agent as it is.
    lookup.to_return(json({ hosts: [ host(77, state: "active", managed: false) ] }))
    stub_request(:post, "#{api}/hosts").to_return(json({ error: { code: "host_exists", host_id: 77 } }, status: 409))
    reads(77, state: "active", managed: false)
    expect(env_for(unversioned)).to eq("OP_WORKS_FLEET_SERVER" => "https://fleet.example.lan", "OP_WORKS_FLEET_HOST_ID" => "77")
    instance.update!(fleet_host_id: 245)
    reads(245, state: "active")
    expect(env_for(old)).to eq("OP_WORKS_FLEET_SERVER" => "https://fleet.example.lan", "OP_WORKS_FLEET_HOST_ID" => "245")
  end

  it "needs Fleet Security only for a file that lists the agent, and says why it can't be used" do
    expect(env_for(bare.content)).to eq({})
    expect(env_for("- not: [a mapping")).to eq({}) # unreadable: not the agent's
    preregisters.to_timeout
    expect { env_for }.to raise_error(Runs::Failure) { expect([ _1.reason, _1.message ]).to match([ "error", start_with("Fleet Security couldn't be reached") ]) }
    stub_request(:post, "#{api}/hosts").to_return(json({ error: { code: "too_many_pending_hosts" } }, status: 409))
    expect { env_for }.to raise_error(Runs::Failure) { expect(_1.reason).to eq("refused") }

    Integration.for("fleet_cmdb").update_columns(credential_box: "not a box".b)
    expect { env_for }.to raise_error(Runs::Failure, "The fleet agent needs Fleet Security: Fleet Security's saved credential can't be opened by this worker: save it again in Settings, Integrations")
    fleet_cmdb!
    allow(Integrations::FleetCmdb).to receive(:new).and_raise(Runs::Failure.new("refused", "Fleet Security's API address is its public dashboard name"))
    expect { env_for }.to raise_error(Runs::Failure, "The fleet agent needs Fleet Security: Fleet Security's API address is its public dashboard name")
    Integration.for("fleet_cmdb").destroy!
    expect { env_for }.to raise_error(Runs::Failure, "The fleet agent needs Fleet Security: #{Runs::FleetEnrollment::NOT_READY}")
    Instance.where(id: instance.id).update_all(removed_at: Time.current)
    fleet_cmdb!
    allow(Integrations::FleetCmdb).to receive(:new).and_call_original
    expect { env_for }.to raise_error(Runs::Failure, "stg-shadetree isn't an instance in shadetree (Legacy) now")
  end

  it "uninstalls on Remove before the services, then retires the stored host in a run of its own; without one, says to retire it by hand" do
    instance.update!(fleet_host_id: 245, fleet_liveness: "online")
    change = apply!({ "docker" => {} }, uninstall: [ "fleet_agent" ])
    expect(change).to have_attributes(state: "applied", removes_agent?: true, fleet_host_id: 245, fleet_state: "retiring")
    expect(playbooks).to eq(%w[fleet_agent_remove.yml playbook.yml])
    expect(tool_calls("ansible-playbook").map { _1["env"].key?("OP_WORKS_FLEET_TOKEN") }).to eq([ false, false ])
    expect(change.fleet_run).to have_attributes(job_type: "fleet_retire", parameters: { "tenant" => "legacy/shadetree", "change_request" => change.id })
    expect(lines(change.apply_run)).to include("Retiring stg-shadetree's host in Fleet Security (#245) in a run of its own.")

    change.update_columns(state: "rejected", fleet_state: nil) # done with
    instance.update!(fleet_host_id: nil)
    FileUtils.rm_f(fake.join("calls"))
    change = apply!({ "docker" => {} }, uninstall: [ "fleet_agent" ])
    expect(change).to have_attributes(state: "applied", fleet_state: "by_hand", fleet_note: start_with("The console didn't pre-register stg-shadetree's host in Fleet Security"))
    expect(change.fleet_run).to be_nil

    change.update_columns(state: "rejected")
    allow_any_instance_of(ChangeRequest).to receive(:retire_fleet_host!).and_raise(ActiveRecord::ConnectionTimeoutError)
    instance.update!(fleet_host_id: 245)
    change = apply!({ "docker" => {} }, uninstall: [ "fleet_agent" ])
    expect(change.state).to eq("applied")
    expect(lines(change.apply_run)).to include("Couldn't start retiring the host in Fleet Security (ConnectionTimeoutError); the change's page offers it again.")
    # Recorded outside the transaction that rolled back: the page offers the way out, and a reinstall waits for it.
    expect(change).to have_attributes(fleet_state: "retire_failed", fleet_host_id: 245, fleet_retire_again?: true)
    expect(ServicesRequest.install(instance:, service: "fleet_agent").agent_refusal).to start_with("Change ##{change.id} removed the fleet agent")
    allow_any_instance_of(ChangeRequest).to receive(:retire_fleet_host!).and_call_original
    expect(change.retire_fleet_host!(actor: operator, again: true)).to be(true)
    expect(change.reload).to have_attributes(fleet_state: "retiring", fleet_run: have_attributes(job_type: "fleet_retire"))
  end

  it "records a services change's steps (CHANGE-STEPS), the agent's uninstall first", :records_steps do
    expect(steps_of(apply!({ "docker" => {} }))).to eq([ "final_checks done", "update_services done" ])
    ChangeRequest.last.update_columns(state: "rejected")
    expect(steps_of(apply!({ "docker" => {} }, uninstall: [ "fleet_agent" ]))).to eq([ "final_checks done", "uninstall_agent done", "update_services done" ])
  end

  # Review of #313: a VM whose agent was enrolled before the console stored ids, maybe under another hostname. The worker
  # pre-registers a host by the VM's name and gives a token; the role finds the agent and says so; the worker retires the
  # host it made and keeps nothing.
  it "retires the host it pre-registered when the role finds an agent enrolled already, and keeps no id" do
    preregisters.to_return(issued(245))
    answer("report", %(ok: [#{host_name}] => {\n    "msg": "#{Runs::FleetEnrollment::ENROLLED_ALREADY}"\n}\n))
    retire = stub_request(:post, "#{api}/hosts/245/retire").with(body: { hostname: "stg-shadetree" }.to_json).to_return(json({ host: host(245, state: "retired") }))
    change = apply!({ "fleet_agent" => { "version" => "0.2.0" } })
    expect(change.state).to eq("applied")
    expect(retire).to have_been_made.once
    expect(instance.reload).to have_attributes(fleet_host_id: nil, fleet_liveness: nil)
    expect(tool_calls("ansible-playbook").sole["env"]["ANSIBLE_DISPLAY_OK_HOSTS"]).to eq("True") # the report is an ok result
    expect(lines(change.apply_run)).to include("stg-shadetree's agent was enrolled already, under a host the console didn't record: Fleet Security host #245, which this run " \
                                               "pre-registered, is retired again and not kept. Remove of the agent on stg-shadetree leaves its real host to retire in Fleet Security by hand.")

    instance.update!(fleet_host_id: 245)
    reads(245, state: "pending")
    stub_request(:post, "#{api}/hosts/245/enrollment_token").to_return(issued(245))
    retire.to_return(json({ error: { code: "internal_error" } }, status: 500))
    change.update_columns(state: "rejected")
    change = apply!({ "fleet_agent" => { "version" => "0.2.0" } })
    expect(instance.reload.fleet_host_id).to be_nil
    expect(lines(change.apply_run).join("\n")).to include("isn't kept; retiring it failed (Fleet Security answered HTTP 500 (internal_error)): retire it in Fleet Security by hand.")

    # Enrolled already with no token given (the worker made no host): nothing to retire.
    reads(246, state: "active", liveness: "online")
    instance.update!(fleet_host_id: 246)
    change.update_columns(state: "rejected")
    apply!({ "fleet_agent" => { "version" => "0.2.0" } })
    expect(instance.reload.fleet_host_id).to eq(246)
  end

  it "retires the host as soon as the uninstall finished, even when the services then fail" do
    instance.update!(fleet_host_id: 245)
    answer("recap_main", "#{host_name} : ok=1 changed=0 unreachable=0 failed=1 skipped=0")
    change = apply!({ "docker" => {} }, uninstall: [ "fleet_agent" ])
    expect(change).to have_attributes(state: "failed", fleet_host_id: 245, fleet_state: "retiring")
    expect(change.fleet_run).to have_attributes(job_type: "fleet_retire")
    expect(playbooks).to eq(%w[fleet_agent_remove.yml playbook.yml])
    change.update_columns(fleet_state: "retire_failed")
    expect(change.reload.fleet_retire_again?).to be(true) # the agent is gone either way
    change.update_columns(fleet_state: nil)
    expect(change.reload.fleet_retire_again?).to be(false) # nothing says the uninstall ran
  end

  it "finishes when the agent was the instance's only service: playbook.yml has nothing left to do there" do
    instance.update!(fleet_host_id: 245)
    answer("recap_main", "PLAY [Docker] ***\nskipping: no hosts matched\nPLAY RECAP ***")
    change = apply!({}, uninstall: [ "fleet_agent" ])
    expect(change).to have_attributes(state: "applied", fleet_state: "retiring")
    expect(change.apply_run.summary).to eq("Applied: 0 tasks changed.")
    expect(Run.where(job_type: "plan", root: change.root)).to exist
    expect(Run.where(job_type: "service_check")).not_to exist # it would have no recap to read
  end

  it "says nothing was changed when the instance can't be reached, unless Fleet Security was written to first" do
    answer("recap", "#{host_name} : ok=0 changed=0 unreachable=1 failed=0 skipped=0")
    reads(246, state: "active", liveness: "online")
    instance.update!(fleet_host_id: 246)
    change = apply!({ "fleet_agent" => { "version" => "0.2.0" } })
    expect(change).to have_attributes(state: "failed", failure: start_with("Can't reach stg-shadetree"), untouched?: true) # enrolled: only read
    change.update_columns(state: "rejected")
    instance.update!(fleet_host_id: nil)
    preregisters.to_return(json({ error: { code: "host_exists", message: "exists", host_id: 246 } }, status: 409))
    change = apply!({ "fleet_agent" => { "version" => "0.2.0" } })
    expect(change).to have_attributes(state: "failed", failure: start_with("Can't reach"), untouched?: true) # it has the host already: nothing written
    change.update_columns(state: "rejected")
    preregisters.to_return(issued(247))
    expect(apply!({ "fleet_agent" => { "version" => "0.2.0" } })).to have_attributes(state: "failed", untouched?: false)
  end

  it "applies nothing else when the uninstall doesn't finish" do
    recap(failed: 1)
    change = apply!({ "docker" => {} }, uninstall: [ "fleet_agent" ])
    expect(change).to have_attributes(state: "failed", failure: "Ansible didn't uninstall the fleet agent from stg-shadetree (0 unreachable, 1 failed): nothing else was applied")
    expect(playbooks).to eq(%w[fleet_agent_remove.yml])
    expect(change).not_to be_untouched
    # What is refused after it, by a later run, doesn't make it untouched again.
    change.apply_run.update_columns(failure_reason: "refused")
    expect(ChangePage.new(change).notice.now).to start_with("It failed partway")
    answer("recap", "")
    change.update!(state: "applying", approved_plan_hash: change.plan_hash, approved_head_sha: "c" * 40)
    Runs::ServiceApplyJob.perform_now(Runs.start!(job_type: "service_apply", parameters: { tenant: "legacy/shadetree", change_request: change.id }, actor: operator).id)
    expect(change.reload.failure).to eq("Ansible didn't uninstall the fleet agent from stg-shadetree (no recap): nothing else was applied")
  end

  it "checks a Remove's uninstall too, before approval" do
    change = ChangeRequest.propose!(root: "legacy/shadetree", title: "Remove Fleet agent", kind: "services", actor: operator,
                                    files: [ { "services" => { "name" => "stg-shadetree", "services" => { "docker" => {} }, "uninstall" => [ "fleet_agent" ] } } ])
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    run = Run.find_by!(job_type: "service_propose")
    Runs::ServiceProposeJob.perform_now(run.id)
    expect(playbooks).to eq(%w[fleet_agent_remove.yml playbook.yml])
    expect(tool_calls("ansible-playbook").map { _1["args"].include?("--check") }).to eq([ true, true ])
    expect(run.reload.summary).to eq("Ansible's check: nothing would change. The fleet agent's uninstall checked: on apply, Ansible runs fleet-agent uninstall, then the worker retires its host in Fleet Security.")
    expect(change.reload.state).to eq("waiting_for_approval")

    answer("recap", "")
    change.update!(state: "failed", merge_sha: "c" * 40)
    main_has(bare.content)
    change.plan_again!(actor: operator)
    again = Run.where(job_type: "service_propose").last
    Runs::ServiceProposeJob.perform_now(again.id)
    expect(again.reload.summary).to end_with("The fleet agent's uninstall: its check didn't finish; read the log before approving.")
  end

  it "reads whether the host is online after each services check, and logs a reading it couldn't make" do
    instance.update!(fleet_host_id: 245)
    reads(245, state: "active", liveness: "stale")
    check = Runs.check_services!(tenant: "legacy/shadetree", name: "stg-shadetree", actor: operator)
    Runs::ServiceCheckJob.perform_now(check.id)
    expect(instance.reload).to have_attributes(fleet_liveness: "stale")
    reads(245, state: "pending")
    Runs::ServiceCheckJob.perform_now(Runs.check_services!(tenant: "legacy/shadetree", name: "stg-shadetree", actor: operator).id)
    expect(instance.reload.fleet_liveness).to eq("pending") # no liveness before the first heartbeat: its enrollment state
    stub_request(:get, "#{api}/hosts/245").to_return(json({ error: { code: "not_found" } }, status: 404))
    second = Runs.check_services!(tenant: "legacy/shadetree", name: "stg-shadetree", actor: operator)
    Runs::ServiceCheckJob.perform_now(second.id)
    expect(second.reload.state).to eq("succeeded")
    expect(lines(second).last).to eq("Couldn't read stg-shadetree's host in Fleet Security (Fleet Security answered HTTP 404 (not_found)); its card shows the last reading.")
  end
end
