require "rails_helper"

# A service's data moved to another disk (MOUNT-MOVE, FR-7.3): the request, the change its worker checks, copies for, merges
# and moves, what every way it can stop leaves, and the old copy. Against stand-ins for git and Ansible: what happens on an
# instance is ansible/tests/test_postgres_move.py's and real_postgres_move.py's.
RSpec.describe "Moving a service's data" do
  include_context "terraform stand-ins"

  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:host) { "db-1-vm.hostilecity.net" }
  let(:postgres) { { "app_user" => "shop", "app_databases" => [ "shop" ], "app_password" => { "secret" => "SHOP_DB_PASSWORD" } } }
  let(:services) { { "docker" => {}, "postgres" => postgres } }
  let(:on_volume) { { "docker" => {}, "postgres" => postgres.merge("data_volume" => "data") } }
  let(:path) { Generated::ServicesFile.path_for("shop", "db-1") }
  let(:merge) { a_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge") }
  let(:db) { Instance.create!(tenant: "shop", name: "db-1", address: "module.db-1", in_git: true, in_state: true, power_state: "on") }
  let(:stops) { { "state" => "ready", "bytes" => 642_000_000, "stops" => [ "web" ], "databases" => [ "shop" ] } }

  def content(of) = Generated::ServicesFile.new(tenant: "shop", name: "db-1", services: of, catalog:).content

  def main_has(of)
    FileUtils.mkdir_p(fake.join("files", File.dirname(path)))
    fake.join("files", path).write(content(of))
  end

  def recorded(of) = InstanceService.find_or_initialize_by(tenant: "shop", name: "db-1").update!(state: "generated", services: of, commit_sha: main_sha, synced_at: Time.current)

  # What postgres_move.yml prints for a step, and its recap.
  def answers(step, said, doing: [], failed: %w[refused back].include?(said&.fetch("state")) ? 1 : 0, unreachable: 0)
    lines = [ *doing.map { "OP_WORKS_POSTGRES_MOVING #{_1.to_json}" }, *("OP_WORKS_POSTGRES_MOVE #{said.to_json}" if said) ]
    fake.join("move_#{step}").write(lines.map { "ok: [#{host}] => {\n    \"msg\": #{_1.to_json}\n}\n" }.join + "PLAY RECAP ****\n#{host} : ok=5 changed=1 unreachable=#{unreachable} failed=#{failed} skipped=0\n")
  end

  def plays = tool_calls("ansible-playbook").map { |call| (vars = call["args"].find { _1.include?("postgres_move_step") }) ? JSON.parse(vars)["postgres_move_step"] : call["args"].first }

  # Its pull request, for a check of it again.
  def still_open(change)
    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42")
      .to_return(status: 200, body: { merged: false, state: "open", mergeable: true, mergeable_state: "clean", head: { ref: change.branch, repo: { full_name: "hostilecity/op-works" } }, base: { ref: "main" } }.to_json)
  end

  def request(to: "data", **) = MountMoveRequest.new(instance: db, to:, **)

  def proposed(change)
    Runs::ServiceProposeJob.perform_now(Run.where(job_type: "service_propose").last.id)
    change.reload
  end

  def opened(**) = proposed(request(**).submit!(actor: operator))

  # Main has the change's file from the merge on.
  def applied(change, main: on_volume)
    change.update_columns(branch: "console/change-1")
    stub_ci(ci_passed, head: change.head_sha)
    # The stand-in's git says HEAD's id for ansible/'s tree too: main's after the merge.
    change.update_columns(plan_hash: Runs::ServicesPlan.for(change.files.first.dig("services", "content"), "c" * 40, nil).fingerprint)
    change.approve!(actor: operator, plan_hash: change.plan_hash)
    main_has(main)
    answer("head", "c" * 40)
    FileUtils.rm_f(fake.join("calls"))
    Runs::ServiceApplyJob.perform_now(change.reload.apply_run.id)
    change.reload
  end

  before do
    new_tenant!("shop", root_written: true)
    db
    StoredCatalog.record!(catalog:, commit_sha: main_sha)
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXk' * 9}\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }
    ServiceSecret.put!(name: "SHOP_DB_PASSWORD", value: "a-password-for-the-shop", actor: operator)
    %w[data media].each { |name| Volume.create!(tenant: "shop", address: "module.db-1.#{name}", path: "volumes/db-1/#{name}.vmdk", name:, instance_name: "db-1", observed_at: Time.current, declared_gb: 40) }
    recorded(services)
    FileUtils.mkdir_p(fake.join("files/ansible"))
    FileUtils.cp_r(Rails.root.join("../ansible/roles"), fake.join("files/ansible"))
    main_has(services)
    answer("inventory.json", { "_meta" => { "hostvars" => { host => { "instance_tenant" => "shop", "instance_name" => "db-1" } } } }.to_json)
    answers("check", stops)
    answers("copy", { "state" => "copied" }, doing: [ { "doing" => "copying", "copied" => 642_000_000, "of" => 642_000_000 } ])
    answers("move", { "state" => "moved", "old" => "/opt/postgres/data.moved-1", "bytes" => 642_000_000, "seconds" => 8, "not_started" => [] }, doing: %w[stopping finishing starting].map { { "doing" => _1 } })
    answers("cancel", { "state" => "cancelled" })
    answers("discard", { "state" => "discarded" })
    fake.join("recap").write("#{host} : ok=9 changed=0 unreachable=0 failed=0 skipped=0")
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    { "ansible-inventory" => %(cat "#{fake}/inventory.json"),
      "ansible-playbook" => <<~SH }.each do |tool, body|
        for step in check copy move cancel discard; do
          case "$*" in *'"postgres_move_step":"'$step'"'*) cat "#{fake}/move_$step"; exit 0 ;; esac
        done
        echo "PLAY RECAP ****"; cat "#{fake}/recap"; echo
      SH
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    [ Runs::ServiceProposeJob, Runs::ServiceApplyJob, Runs::OldCopyJob ].each do |job|
      stub_const("#{job}::WORKSPACES", -> { workspaces })
      stub_const("#{job}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    end
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
  end

  describe MountMoveRequest do
    it "is a services change with this one path placed elsewhere, to a volume or back" do
      change = request.submit!(actor: operator)
      expect(change).to have_attributes(kind: "services", state: "proposing", title: "Move PostgreSQL data directory on db-1 in shop to volume data",
                                        data_move: { "service" => "postgres", "input" => "data_volume", "from" => nil, "to" => "data", "backup" => nil })
      expect(change.files.first.dig("services", "services")).to eq(on_volume)
      expect(change.files.first.dig("services", "content")).to eq(content(on_volume))

      change.update!(state: "rejected")
      recorded(on_volume)
      back = request(to: "").submit!(actor: operator)
      expect(back.files.first.dig("services", "services")).to eq(services) # the system disk is the input left out
      expect(back.data_move).to include("from" => "data", "to" => nil)
      back.update!(state: "rejected")
      expect(request(to: "media").submit!(actor: operator).data_move).to include("from" => "data", "to" => "media")
    end

    it "is refused where it can't be done" do
      why = ->(**options) { request(**options).tap(&:valid?).errors.full_messages.first }
      expect(why.(to: "elsewhere")).to eq("PostgreSQL data directory can't go on elsewhere: it isn't one of db-1's volumes.")
      expect(why.(to: nil)).to eq("PostgreSQL data directory is on the system disk already.")
      expect(why.(service: "docker", input: "data_root_volume")).to eq("Only PostgreSQL's data can be moved to another disk so far.")
      db.update!(power_state: "off")
      expect(why.()).to eq("Start db-1 first: its data is copied there.")
      db.update!(power_state: "on")
      recorded("docker" => {})
      expect(why.()).to eq("PostgreSQL isn't on db-1.")
      recorded(services)
      open = ChangeRequest.propose!(root: "shop", title: "Services on db-1", kind: "services", actor: operator, files: [ { "services" => { "name" => "db-1", "services" => { "docker" => {} } } } ])
      expect(why.()).to eq("Change ##{open.id} for db-1's services is still open.")
      expect(request.submit!(actor: operator)).to be_nil
      open.update!(state: "rejected")
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      expect(why.()).to eq("db-1 runs this console: its database can't be moved from here.")
    end

    it "is the only change that moves anything: an edit still can't" do
      edit = ServicesRequest.new(instance: db, services: on_volume)
      expect(edit).not_to be_valid
      expect(edit.errors.full_messages).to eq([ "PostgreSQL data directory is set at install: it stays on the system disk. Nothing ever moves." ])
    end

    it "has the rule for an instance without a backup in one place" do
      expect(request).to be_valid
      stub_const("MountMoveRequest::NEEDS_BACKUP", true)
      expect(request.tap(&:valid?).errors.full_messages).to eq([ "db-1 has no backup: set one up first." ])
    end

    it "takes the backup first when there is one, whose run opens the change once it succeeded" do
      expect(request.tap { _1.back_up!(actor: operator) }.errors.full_messages).to eq([ "db-1 has no backup to take first." ])
      recorded(services.merge("backup_agent" => { "method" => "pg_dump", "databases" => %w[shop], "at" => "03:00", "interval" => "weekly" }))
      expect(request(to: "elsewhere").back_up!(actor: operator)).to be_nil
      run = request.back_up!(actor: operator)
      expect(run).to have_attributes(job_type: "backup_now", parameters: include("instance" => "db-1", "move_to" => "data"))
      expect(request.tap { _1.back_up!(actor: operator) }.errors.full_messages).to eq([ "A backup of db-1 is running already: move it once that ends." ])
      allow(Runs).to receive(:back_up_now!).and_raise(Runs::Rebooting, "db-1 is rebooting")
      expect(request.tap { _1.back_up!(actor: operator) }.errors.full_messages).to eq([ "db-1 is rebooting" ])

      operator.update!(email: "owner@example.com") unless operator.allowlisted?
      job = Runs::BackupNowJob.new
      log = instance_double(RunLog, console: nil)
      allow(run).to receive(:starter).and_return(operator)
      allow(operator).to receive(:allowlisted?).and_return(true)
      run.update_columns(state: "succeeded", summary: "Backed up.")
      job.send(:open_move, run, log)
      change = ChangeRequest.last
      expect(change.data_move).to include("to" => "data", "backup" => run.id)
      expect(run.summary).to eq("Backed up. Opened the move, change ##{change.id}.")
      expect { job.send(:open_move, run, log) }.to raise_error(Runs::Failure, "The backup succeeded, but the move wasn't opened: Change ##{change.id} for db-1's services is still open.")
      db.update!(removed_at: Time.current)
      expect { job.send(:open_move, run, log) }.to raise_error(Runs::Failure, "The backup succeeded, but the move wasn't opened: db-1 isn't an instance in shop now.")
      allow(operator).to receive(:allowlisted?).and_return(false)
      expect { job.send(:open_move, run, log) }.to raise_error(Runs::Failure, "The backup succeeded, but the move wasn't opened: whoever started it is no longer on the allowlist.")
    end
  end

  describe "its check" do
    it "asks the instance whether it can move, changing nothing, and says what will happen" do
      change = opened
      expect(change).to have_attributes(state: "waiting_for_approval", failure: nil)
      expect(plays).to eq(%w[check])
      call = tool_calls("ansible-playbook").sole["args"]
      expect(call).to include("postgres_move.yml", "--check", "--limit", host)
      expect(JSON.parse(call.find { _1.include?("postgres_move_step") })).to eq("postgres_move_stays" => false, "postgres_move_step" => "check", "postgres_move_id" => change.id, "postgres_move_from_volume" => "", "postgres_move_to_volume" => "data")
      expect(change.plan_run.summary).to eq("612 MB to move to volume data.")
      facts = change.plan_facts
      expect(facts["rows"]).to eq([ { "label" => "PostgreSQL's data, 612 MB", "was" => "System disk", "value" => "data" } ])
      expect(facts["effects"].map { _1["text"] }).to eq([ "PostgreSQL and web stop while the last changes are copied", "db-1 has no backup", "612 MB is copied while PostgreSQL runs", "The old copy stays on the system disk until you remove it" ])
    end

    it "refuses with the instance's own words, and is asked again" do
      answers("check", { "state" => "refused", "why" => "Not enough free disk on data: it has 0.5 GB" })
      change = opened
      expect(change).to have_attributes(state: "failed", failure: "Not enough free disk on data: it has 0.5 GB", replan?: true, merge_sha: nil)
      answers("check", nil, failed: 1)
      change.update!(state: "rejected")
      expect(opened.failure).to eq("Whether its data can move couldn't be checked: read the log")
    end
  end

  describe "its apply" do
    it "copies before the merge, then moves it and applies its role alone", :records_steps do
      change = applied(opened)
      expect(change).to have_attributes(state: "applied", failure: nil)
      expect(merge).to have_been_made.once
      expect(plays).to eq(%w[copy move playbook.yml])
      expect(tool_calls("ansible-playbook").last["args"]).to include("--tags", "postgres")
      expect(steps_of(change)).to eq([ "final_checks done", "copy_data done", "stop_service done", "copy_changes done", "start_moved done" ])
      expect(ChangeSteps.new(change).to_a.map(&:label)).to eq([ "Final checks", "Copy the data", "Stop PostgreSQL", "Copy the last changes", "Start PostgreSQL from data" ])
      expect(change.data_move["kept"]).to eq("path" => "/opt/postgres/data.moved-1", "bytes" => 642_000_000)
      expect(change.data_move["moved"]).to include("seconds" => 8, "at" => be_present)
      expect(change.data_move).not_to have_key("copying")
      expect(Runs::DataMove.progress(change.apply_run)).to eq("copied" => 642_000_000, "of" => 642_000_000)
      expect(Runs::DataMove.progress(change.plan_run)).to be_nil
    end

    it "merges nothing when the first copy fails, drops what there is of it, and is tried again" do
      answers("copy", { "state" => "refused", "why" => "the copy failed (No space left on device)" })
      change = applied(opened)
      expect(change).to have_attributes(state: "failed", merge_sha: nil, failure: "The copy failed (No space left on device).", approved_at: nil, replan?: true, plan_again?: true, stopped_data_move?: false)
      expect(change).to be_untouched
      expect(plays).to eq(%w[copy cancel])
      expect(change.data_move).not_to have_key("copying")
      expect(Run.where(job_type: "pull_close")).to be_empty

      still_open(change)
      main_has(services) # nothing was merged
      answer("head", main_sha)
      answer("branch_head", change.replan_head_sha)
      expect(change.plan_again!(actor: operator)).to be(true)
      expect(proposed(change)).to have_attributes(state: "waiting_for_approval", failure: nil, pr_number: 42)
      answers("copy", nil, failed: 1)
      expect(applied(change).failure).to eq("The data couldn't be copied: read the log.")
      expect(merge).not_to have_been_made
    end

    it "drops the copy it couldn't reach once the change is rejected" do
      answers("copy", nil, failed: 1)
      answers("cancel", nil, failed: 1)
      change = applied(opened)
      expect(change.data_move).to include("copying" => true)
      expect(change.reject!(actor: operator)).to be(true)
      run = Run.find_by!(job_type: "old_copy")
      Runs::OldCopyJob.perform_now(run.id)
      expect(lines(run.reload).last).to eq("Failed: The unfinished copy wasn't removed from db-1.")
      run.update_columns(state: "queued", failure_reason: nil, finished_at: nil)
      answers("cancel", { "state" => "cancelled" })
      Runs::OldCopyJob.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "succeeded", summary: "Removed the unfinished copy from db-1.")
      expect(change.reload.data_move).not_to have_key("copying")
    end

    it "says so when the room isn't what was last measured" do
      SizeSample.create!(tenant: "shop", name: "db-1", kind: "filesystem", subject: "/srv/data", bytes: 1.gigabyte, capacity: 40.gigabytes, taken_at: Time.current)
      answers("copy", { "state" => "refused", "why" => "Not enough free disk on data: it has 0.5 GB" })
      expect(applied(opened).failure).to eq("Not enough free disk on data: it has 0.5 GB. When it was last measured it had 39 GB.")
    end

    it "has its turn with the changes that turn its instance off: one waits for the other" do
      change = opened
      grow = ChangeRequest.new(kind: "resize", root: "shop", target_path: db.instance_file, files: [ { "write" => { "name" => "db-1" } } ], state: "applying", title: "Resize db-1", approved_plan_hash: "f" * 64, **ChangeRequest.requested_by(operator))
      grow.save!(validate: false)
      run = Run.create!(job_type: "apply", state: "running", root: "shop", turn_roots: [ "shop" ], started_at: Time.current, parameters: { "tenant" => "shop", "change_request" => grow.id }, **Run.starter_columns(operator))
      grow.update_columns(apply_run_id: run.id)
      expect(applied(change)).to have_attributes(state: "applying", merge_sha: nil)
      expect(change.apply_run.reload.ci_wait).to include("said" => "Waiting for change ##{grow.id} on db-1 to end first.")
      expect(fake.join("calls")).not_to exist

      run.update_columns(state: "succeeded", turn_roots: nil)
      expect(DataMoveHold.at_work(change)).to be_nil
      expect(DataMoveHold.at_work(grow)).to be_nil # it waits itself, and has had no turn
      change.note_data_move!(turn: change.apply_run_id)
      expect(DataMoveHold.at_work(grow)).to eq(change)
      expect(DataMoveHold.at_work(ChangeRequest.new(kind: "access", root: "shop"))).to be_nil
    end

    it "drops the first copy when GitHub doesn't merge, and lets a stopping worker leave it" do
      change = opened
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 409, body: { message: "Head branch was modified" }.to_json, headers: { "Content-Type" => "application/json" })
      applied(change)
      expect(change.reload.merge_sha).to be_nil
      expect(plays).to eq(%w[copy cancel])
      job = Runs::ServiceApplyJob.new
      expect { job.send(:with_first_copy, change, nil, nil) { raise Runs::Failure.new("interrupted", "stopping") } }.to raise_error(Runs::Failure, "stopping")
    end

    it "moves nothing when main isn't what was approved, and drops the first copy" do
      change = applied(opened, main: on_volume.merge("docker" => {}, "postgres" => on_volume["postgres"].merge("app_databases" => %w[shop other])))
      expect(change).to have_attributes(state: "waiting_for_approval", merged?: true)
      expect(plays).to eq(%w[copy cancel check])
      answers("cancel", nil)
      log = instance_double(RunLog, console: nil)
      job = Runs::ServiceApplyJob.new
      allow(job).to receive(:move_play).and_raise(Runs::Failure.new("error", "it broke"))
      job.send(:drop_first_copy, change, log, nil, nil)
      expect(log).to have_received(:console).with("The first copy wasn't removed (it broke): the next move does it.")
    end

    {
      "a refusal, which went back" => [ { "state" => "refused", "why" => "PostgreSQL didn't shut down cleanly. PostgreSQL runs from /opt/postgres/data again, as before" }, "PostgreSQL didn't shut down cleanly. PostgreSQL runs from /opt/postgres/data again, as before.", %w[copy move cancel] ],
      "a script cut off, which went back" => [ { "state" => "back" }, "The move was cut off on db-1, and its data is where it was.", %w[copy move] ],
      "an instance that stopped answering" => [ nil, "db-1 stopped answering during the move. The move ends there by itself: try again to see how it ended.", %w[copy move] ]
    }.each do |what, (said, words, played)|
      it "is failed and merged after #{what}: tried again it moves, and what moved meanwhile isn't moved again" do
        answers("move", said, failed: 1)
        change = applied(opened)
        expect(change).to have_attributes(state: "failed", merged?: true, failure: words, plan_again?: true, stopped_data_move?: true)
        expect(plays).to eq(played)
        expect(change.data_move["kept"]).to be_nil

        answers("check", { "state" => "moved", "old" => "/opt/postgres/data.moved-1" })
        answers("move", { "state" => "moved", "old" => "/opt/postgres/data.moved-1" })
        change.plan_again!(actor: operator)
        expect(proposed(change)).to have_attributes(state: "waiting_for_approval", failure: nil)
        expect(change.plan_run.summary).to eq("The data is on volume data already.")
        change = applied(change)
        expect(change).to have_attributes(state: "applied", failure: nil)
        expect(plays).to eq(%w[move playbook.yml]) # merged: no first copy of its own
        expect(change.data_move["kept"]).to eq("path" => "/opt/postgres/data.moved-1")
      end
    end

    it "keeps what a move left behind when the role fails after it, and says what didn't start again" do
      answers("move", { "state" => "moved", "old" => "/opt/postgres/data.moved-1", "bytes" => 1, "not_started" => %w[web worker], "came" => %w[shop-2], "replaced" => %w[shop-1] })
      fake.join("recap").write("#{host} : ok=9 changed=0 unreachable=0 failed=1 skipped=0")
      change = applied(opened)
      expect(change).to have_attributes(state: "failed", stopped_data_move?: true)
      expect(change.data_move["kept"]).to include("path" => "/opt/postgres/data.moved-1")
      expect(lines(change.apply_run)).to include("web and worker didn't start again: start them by hand.", "shop-2 started during the move.", "shop-1 stayed stopped: a deploy put another in its place.")
    end

    it "says that a line isn't the play's when it can't be read" do
      job, change = Runs::ServiceApplyJob.new, opened
      run = Run.create!(job_type: "service_apply", state: "running", root: "shop", parameters: { "tenant" => "shop", "change_request" => 1 }, **Run.starter_columns(operator))
      run.log_lines.create!(position: 1, stream: "out", text: %(    "msg": "OP_WORKS_POSTGRES_MOVING {\\"copied\\" oops"))
      expect(Runs::DataMove.progress(run)).to be_nil
      job.instance_variable_set(:@run, run)
      allow(job).to receive_messages(playbook: nil, steps: nil)
      allow(job).to receive(:follow_move) { run.log_lines.create!(position: 2, stream: "out", text: %(    "msg": "OP_WORKS_POSTGRES_MOVE {oops")) }
      expect { job.send(:move_play, change, nil, nil, host, "move") }.to raise_error(Runs::Failure, "A line the play printed isn't the shape it prints.")
      allow(job).to receive(:follow_move) { run.log_lines.create!(position: 3, stream: "out", text: %(    "msg": "OP_WORKS_POSTGRES_MOVE {).ljust(RunLog::MAX_REPORT, "x")) }
      expect { job.send(:move_play, change, nil, nil, host, "move") }.to raise_error(Runs::Failure, "The play's PostgreSQL report is too long to read.")
    end
  end

  describe "while it applies" do
    let!(:change) { opened.tap { _1.update_columns(state: "applying", approved_plan_hash: _1.plan_hash, approved_head_sha: _1.head_sha, apply_run_id: Run.last.id) } }
    let(:why) { "PostgreSQL's data is moving to another disk on db-1 (change ##{change.id}): try again once that's done." }

    def refused(job, type, **more)
      run = Run.create!(job_type: type, state: "queued", root: "shop", parameters: { "tenant" => "shop", "instance" => "db-1", **more.stringify_keys }, **Run.starter_columns(operator))
      FileUtils.rm_f(fake.join("calls"))
      job.perform_now(run.id)
      [ run.reload.failure_reason, lines(run).last ]
    end

    before do
      [ Runs::BackupNowJob, Runs::RestoreJob, Runs::PostgresMaintenanceJob ].each do |job|
        stub_const("#{job}::WORKSPACES", -> { workspaces })
        allow(job).to receive(:perform_later)
      end
      Integration.transaction { Integration.for("backup_bucket").change!(settings: { bucket: "example-backups" }, secret: BackupBundle.credential, actor: operator) }
    end

    it "is asked again as each run starts, but by its own backup" do
      expect(refused(Runs::BackupNowJob, "backup_now")).to eq([ "refused", "Failed: #{why}" ])
      expect(refused(Runs::RestoreJob, "restore", database: "shop")).to eq([ "refused", "Failed: #{why}" ])
      expect(refused(Runs::PostgresMaintenanceJob, "postgres_maintenance", action: "vacuum", database: "shop")).to eq([ "refused", "Failed: #{why}" ])
      expect(refused(Runs::BackupNowJob, "backup_now", move_to: "data").last).not_to include(why)
      change.update_columns(state: "failed", merge_sha: "c" * 40)
      expect(refused(Runs::BackupNowJob, "backup_now").last).not_to include("PostgreSQL's data")
      expect(refused(Runs::RestoreJob, "restore", database: "shop").last).to eq("Failed: The move of PostgreSQL's data on db-1 stopped (change ##{change.id}): finish it first.")
    end
  end

  describe "taken back" do
    let(:stopped) do
      answers("move", { "state" => "back" })
      applied(opened)
    end

    it "is replaced by a move to where the data was, though no plan has recorded main since" do
      stopped
      expect(request(to: "media")).not_to be_valid
      back = request(to: nil)
      expect(back).to be_valid
      expect(back.from).to eq("data")
      change = back.submit!(actor: operator)
      expect(stopped.reload).to have_attributes(state: "superseded", superseded_by: change)
      expect(AuditEvent.where(action: Audit::Actions::CHANGE_SUPERSEDED).last.changeset["state"]).to eq(%w[failed superseded])
      expect(change.files.first.dig("services", "services")).to eq(services)
      answers("check", { "state" => "moved", "old" => nil })
      answers("copy", { "state" => "moved", "old" => nil })
      answers("move", { "state" => "moved", "old" => nil })
      answer("head", main_sha)
      proposed(change)
      expect(ChangeTitle.new(change).now).to eq("Cancel moving PostgreSQL's data to data")
      expect(change.plan_facts["rows"]).to be_empty
      expect(change.plan_facts["effects"].map { _1["text"] }).to eq([ "PostgreSQL stays on the system disk. Nothing is copied, and nothing stops" ])
      change = applied(change, main: services)
      expect(change).to have_attributes(state: "applied", failure: nil)
      expect(ChangeSteps.new(change).to_a.map(&:label)).to eq([ "Final checks", "Update db-1's services" ])
      expect(change.data_move["kept"]).to be_nil
    end

    it "isn't replaced while it runs again" do
      stopped
      placement = request(to: nil).send(:placement)
      expect(placement).to be_valid
      allow(placement).to receive(:reset_checks)
      ChangeRequest.where(id: stopped.id).update_all(state: "proposing")
      expect(placement.submit!(actor: operator, title: "Back")).to be_nil
      expect(placement.errors.full_messages).to eq([ "Change ##{stopped.id} is running again." ])
      expect(MountMoveRequest::Placement.new(instance: db, service: "postgres", input: "data_volume", to: "elsewhere").submit!(actor: operator, title: "x")).to be_nil
    end
  end

  # Main then says that the data is on the volume, while it may still be on the disk that a rebuild or a retire deletes.
  describe "stopped once main has it" do
    let(:stopped) do
      answers("move", { "state" => "back" })
      applied(opened)
    end
    let(:words) { "The move of PostgreSQL's data on db-1 isn't finished (change ##{stopped.id}): finish it, or move it back, first." }

    # Whatever else is in the way of this spec's bare instance.
    def refusals = [ RebuildRequest, RetireRequest ].map { |request| request.new(instance: db).send(:blocked_by_unfinished_move)&.message }

    it "can't be rejected, however it stopped, and holds a rebuild and a retire" do
      stopped
      allow(MoveRequest).to receive(:console_vm?).and_return(false)
      expect(refusals).to eq([ words ] * 2)
      allow(ChangeRequest).to receive(:generated_values).and_return({ "image_ovf" => "/rails/storage/images/debian13-2026-w47.ova", "volumes" => [] })
      expect(RetireRequest.new(instance: db).refusal).to eq(words)
      expect(RebuildRequest.new(instance: db).send(:blocked_by_change).message).to eq("Change ##{stopped.id} for db-1's services is still open: finish it first.")
      %w[failed waiting_for_approval].each do |state|
        stopped.update!(state:)
        expect(stopped.reject!(actor: operator)).to be(false)
        expect(request(to: nil)).to be_valid # it can be moved back
      end
      expect(refusals).to eq([ words ] * 2)
    end

    it "is open again when the move back is rejected, or closed unmerged" do
      stopped
      back = request(to: nil).submit!(actor: operator)
      expect(refusals).to eq([ words.sub("##{stopped.id}", "##{back.id}") ] * 2)
      back.update!(state: "waiting_for_approval")
      expect(back.reject!(actor: operator)).to be(true)
      expect(stopped.reload).to have_attributes(state: "failed", superseded_by: nil, failure: "The move was cut off on db-1, and its data is where it was.")
      expect(refusals).to eq([ words ] * 2)

      again = request(to: nil).submit!(actor: operator)
      again.failed!(from: "proposing", message: "It broke.", final: true)
      expect(stopped.reload).to be_failed
    end

    describe "and cancelled, when it had ended by itself after all" do
      let(:cancel) do
        stopped
        answers("check", { "state" => "moved", "old" => nil })
        answer("head", main_sha)
        proposed(request(to: nil).submit!(actor: operator))
      end
      let(:elsewhere) { { "state" => "elsewhere", "bytes" => 9, "why" => "PostgreSQL's data is in /srv/data/postgresql/17, as the move that was cut off has ended by itself" } }

      def asked_as_move_back(change)
        expect(change).to have_attributes(state: "proposing", approved_at: nil, approved_plan_hash: nil)
        expect(lines(change.apply_run).last).to start_with("Failed: The move had ended by itself: PostgreSQL runs from data.")
        answers("check", stops)
        answer("head", change.merged? ? "c" * 40 : main_sha)
        answer("branch_head", change.head_sha)
        proposed(change)
        expect(change).to have_attributes(state: "waiting_for_approval", failure: nil)
        expect(ChangeTitle.new(change).now).to eq("Move PostgreSQL's data to the system disk")
        expect(change.plan_facts["effects"].map { _1["text"] }).to include("PostgreSQL and web stop while the last changes are copied", "The move to data had ended by itself, so this one takes the data back", "No backup is taken first")
      end

      { "says so" => {}, "copied it" => { "state" => "copied", "why" => nil } }.each do |what, said|
        it "merges nothing and is asked for again as the move back it is, when the copy step #{what}" do
          change = cancel
          still_open(change)
          answers("copy", elsewhere.merge(said).compact, failed: said.empty? ? 1 : 0)
          applied(change)
          expect(plays).to eq(%w[copy cancel])
          call = tool_calls("ansible-playbook").first["args"].find { _1.include?("postgres_move_step") }
          expect(JSON.parse(call)).to include("postgres_move_stays" => true)
          expect(merge).to have_been_made.once # the first move's
          expect(change.merge_sha).to be_nil
          expect(stopped.reload).to have_attributes(state: "superseded", superseded_by: change)
          still_open(change)
          asked_as_move_back(change)
        end
      end

      it "stops nothing when only the move step finds it" do
        change = cancel
        answers("copy", { "state" => "moved", "old" => nil })
        answers("move", elsewhere, failed: 1)
        applied(change, main: services)
        expect(plays).to eq(%w[copy move cancel])
        expect(change).to be_merged
        asked_as_move_back(change)
      end
    end

    it "is open again when the cancel's check fails, though that can be tried again" do
      stopped
      answers("check", { "state" => "refused", "why" => "the move is still at work on the instance: try again once it has ended there" }, failed: 1)
      answer("head", main_sha)
      cancel = proposed(request(to: nil).submit!(actor: operator))
      expect(cancel).to have_attributes(state: "failed", plan_again?: true)
      expect(stopped.reload).to have_attributes(state: "failed", superseded_by: nil, move_to_take_back?: true)
    end

    it "isn't known to have ended while the worker stopped after the merge" do
      answers("move", nil, failed: 1)
      allow_any_instance_of(Runs::ServiceApplyJob).to receive(:move_data!).and_raise(Runs::Failure.new("interrupted", "the worker stopped")) # rubocop:disable RSpec/AnyInstance
      change = applied(opened)
      expect(change).to have_attributes(state: "failed", merged?: true)
      expect(change.data_move["trying"]).to be(true)
      expect(ChangePage.new(change).notice.now).to eq("It isn't known yet how it ended. PostgreSQL runs from the system disk or data.")
    end

    it "is cancelled as well when it was the instance's second move, whose first keeps its old copy" do
      first = applied(opened)
      recorded(on_volume)
      InstanceService.last.update!(synced_at: 1.minute.from_now)
      on_media = { "docker" => {}, "postgres" => postgres.merge("data_volume" => "media") }
      answers("move", { "state" => "back" })
      answer("head", main_sha)
      second = applied(proposed(request(to: "media").submit!(actor: operator)), main: on_media)
      expect(second).to have_attributes(state: "failed", merged?: true)
      expect(second.data_move).to include("from" => "data", "to" => "media")

      expect(request(to: nil)).not_to be_valid # not to the disk of the move before
      answers("check", { "state" => "moved", "old" => nil })
      answers("copy", { "state" => "moved", "old" => nil })
      answers("move", { "state" => "moved", "old" => nil, "left" => [ "/srv/media/postgresql/17.moving-#{second.id}" ] })
      answer("head", main_sha)
      cancel = proposed(request(to: "data").submit!(actor: operator))
      expect(ChangeTitle.new(cancel).now).to eq("Cancel moving PostgreSQL's data to media")
      expect(cancel.files.first.dig("services", "services")).to eq(on_volume)
      expect(cancel.plan_facts["effects"].map { _1["text"] }).to eq([ "PostgreSQL stays on data. Nothing is copied, and nothing stops" ])
      cancel = applied(cancel, main: on_volume)
      expect(cancel).to have_attributes(state: "applied", failure: nil)
      expect(lines(cancel.apply_run)).to include("The unfinished copy of the move this cancels wasn't removed (/srv/media/postgresql/17.moving-#{second.id}): the next move does it.")
      expect(second.reload).to have_attributes(state: "superseded", superseded_by: cancel)
      expect(ChangeRequest.unfinished_move(db)).to be_nil
      expect(ChangeRequest.kept_copies(db)).to eq([ first ]) # on the system disk, to be removed as before
    end

    it "lets go once a move back is applied" do
      stopped
      answers("check", { "state" => "moved" })
      answers("copy", { "state" => "moved" })
      answers("move", { "state" => "moved" })
      change = request(to: nil).submit!(actor: operator)
      answer("head", main_sha)
      expect(applied(proposed(change), main: services)).to be_applied
      expect(refusals).to eq([ nil, nil ])
    end

    it "lists the copy of a move that finished by itself, and told nobody" do
      answers("move", nil, failed: 1)
      lost = applied(opened)
      expect(lost.data_move["kept"]).to be_nil
      copies = [ { "id" => lost.id, "path" => "/opt/postgres/data.moved-#{lost.id}", "bytes" => 9, "kept_at" => 5 } ]
      back = request(to: nil).submit!(actor: operator)
      answers("check", stops.merge("copies" => copies, "waits_for" => [ "dump (postgres:17)" ]))
      proposed(back)
      expect(ChangeRequest.kept_copies(db)).to eq([ lost ])
      expect(lost.reload.data_move["kept"]).to eq(copies.first.slice("path", "bytes"))
      expect(back.data_move["found"]).to include("waits_for" => [ "dump (postgres:17)" ])
      expect(back.plan_facts["effects"].map { _1["text"] }).to include("It waits for dump (postgres:17) to end first")
      db.update!(removed_at: Time.current)
      expect(Runs::ServiceApplyJob.new.send(:note_copies!, back, copies)).to be_nil
      expect(Runs::ServiceApplyJob.new.send(:note_copies!, back, nil)).to be_nil
    end
  end

  it "drops the first copy of a change whose worker stopped, once the change is rejected" do
    change = opened
    change.note_data_move!(copying: true)
    expect { change.reject!(actor: operator) }.to change { Run.where(job_type: "old_copy").count }.by(1)
    run = Run.where(job_type: "old_copy").last
    answers("cancel", nil, failed: 1)
    Runs::OldCopyJob.perform_now(run.id)
    expect(run.reload.state).to eq("failed")
    answers("cancel", { "state" => "cancelled" })
    run = Runs.remove_old_copy!(change:, actor: operator)
    Runs::OldCopyJob.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "succeeded", summary: "Removed the unfinished copy from db-1.")
    expect(change.reload.data_move).not_to have_key("copying")
  end

  describe "the old copy" do
    let(:moved_away) do
      recorded(on_volume)
      main_has(on_volume)
      answers("move", { "state" => "moved", "old" => "/srv/data/postgresql/17.moved-1", "bytes" => 5 })
      applied(opened(to: nil), main: services).tap { recorded(services) }
    end
    let(:volume) { Volume.find_by!(name: "data") }

    it "keeps its volume in use until it is removed, by a run of its own" do
      change = moved_away
      words = "The copy of its data that change ##{change.id} kept is on /srv/data: it can't be %s until that is removed"
      expect(Volume.kept_refusal("shop", "db-1", "data")).to eq(words % "deleted")
      expect(Volume.kept_refusal("shop", "db-1", "media")).to be_nil
      expect(Volume.kept_refusal("shop", "gone", "data")).to be_nil
      expect(VolumeChangeRequest.new(action: "detach", volume_id: volume.id).send(:use_refusal)).to eq(words % "detached")
      detach = ChangeRequest.new(kind: "volume_detach", root: "shop", target_path: db.instance_file, volume_path: volume.path, files: [])
      expect(detach.volume_in_use).to eq("#{words % 'detached'}. Reject this change.")

      run = Runs.remove_old_copy!(change:, actor: operator)
      FileUtils.rm_f(fake.join("calls"))
      Runs::OldCopyJob.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "succeeded", summary: "Removed /srv/data/postgresql/17.moved-1 from db-1.")
      expect(plays).to eq(%w[discard])
      expect(Volume.kept_refusal("shop", "db-1", "data")).to be_nil
      expect { Runs.remove_old_copy!(change: change.reload, actor: operator) }.to raise_error(Runs::Refused, /kept no copy/)
    end

    # One that no change here made: from before the console was restored from a backup, say.
    it "found on a disk by the daily reading is listed, holds its volume and is removed likewise" do
      list = [ { "id" => 900, "path" => "/srv/data/postgresql/17.moved-900", "bytes" => 7, "kept_at" => 1_766_600_000 } ]
      moved = applied(opened)
      moved.update!(files: moved.files.map { |file| file.deep_merge("services" => { "move" => { "kept" => nil } }) })
      own = { "id" => moved.id, "path" => "/opt/postgres/data.moved-#{moved.id}", "bytes" => 8, "kept_at" => 1_766_600_000 }
      FoundCopy.record!(tenant: "shop", name: "db-1", copies: FoundCopy.parse("OP_WORKS_OLD_COPIES #{[ *list, own ].to_json}"))
      expect(ChangeRequest.kept_copies(db.reload)).to match([ moved, have_attributes(id: 900, root: "shop", volume: "data", kept_at: Time.zone.at(1_766_600_000)) ])
      expect(moved.reload.data_move["kept"]).to eq("path" => own["path"], "bytes" => 8)
      copy = ChangeRequest.kept_copies(db).last
      expect(copy.data_move).to include("from" => "data", "kept" => { "path" => "/srv/data/postgresql/17.moved-900", "bytes" => 7 })
      expect(Volume.kept_refusal("shop", "db-1", "data")).to eq("The copy of its data that a move kept is on /srv/data: it can't be deleted until that is removed")

      run = Runs.remove_old_copy!(change: copy, actor: operator)
      FileUtils.rm_f(fake.join("calls"))
      Runs::OldCopyJob.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "succeeded", summary: "Removed /srv/data/postgresql/17.moved-900 from db-1.")
      expect(JSON.parse(tool_calls("ansible-playbook").last["args"].find { _1.include?("postgres_move_step") })).to include("postgres_move_step" => "discard", "postgres_move_id" => 900, "postgres_move_from_volume" => "data")
      expect(ChangeRequest.kept_copies(db.reload)).to eq([ moved ])
      expect { Runs.remove_old_copy!(change: copy, actor: operator) }.to raise_error(Runs::Refused, /isn't on the instance/)
      expect { Runs.start!(job_type: "old_copy", parameters: { tenant: "shop", instance: "db-1" }, actor: operator) }.to raise_error(Runs::Refused, /one of the two/)
      Runs::OldCopyJob.perform_now(run.tap { _1.update_columns(state: "queued", finished_at: nil, failure_reason: nil) }.id)
      expect(run.reload.state).to eq("failed")
    end

    it "is only read from a list of the shape it has" do
      good = { "id" => 9, "path" => "/opt/postgres/data.moved-9", "bytes" => 1, "kept_at" => 2 }
      expect(FoundCopy.parse("OP_WORKS_OLD_COPIES #{[ good.merge('more' => 1) ].to_json}")).to eq([ good ])
      [ { "id" => "9" }, { "path" => "/etc" }, { "path" => "/opt/postgres/data.moved-8" }, { "path" => "/opt/../data.moved-9" }, { "bytes" => -1 } ].each do |wrong|
        expect(FoundCopy.parse("OP_WORKS_OLD_COPIES #{[ good.merge(wrong) ].to_json}")).to be_nil
      end
      expect(FoundCopy.parse("OP_WORKS_OLD_COPIES {oops")).to be_nil
      expect(FoundCopy.record!(tenant: "shop", name: "gone", copies: [])).to be_nil
    end

    it "calls the system disk what no volume can be called" do
      expect(MountMoveRequest::SYSTEM_DISK).not_to match(Generated::InstanceFile::VOLUME_NAME)
    end

    it "stays in use when its removal is refused" do
      change = moved_away
      answers("discard", { "state" => "refused", "why" => "web uses /srv/data/postgresql/17.moved-1" })
      run = Runs.remove_old_copy!(change:, actor: operator)
      Runs::OldCopyJob.perform_now(run.id)
      expect(lines(run).last).to eq("Failed: The old copy wasn't removed: web uses /srv/data/postgresql/17.moved-1.")
      expect(Volume.kept_refusal("shop", "db-1", "data")).to be_present
    end

    it "on the system disk goes with a rebuild" do
      change = applied(opened)
      expect(ChangeRequest.kept_copies(db)).to eq([ change ])
      ChangeRequest.new(root: "shop", title: "Rebuild db-1", kind: "rebuild", state: "applied", target_path: db.instance_file, files: [ { "write" => {} } ], **ChangeRequest.requested_by(operator)).save!(validate: false)
      expect(ChangeRequest.kept_copies(db)).to be_empty
    end
  end
end
