require "rails_helper"

# Turning maintenance on and off on the worker (INSTANCE-MAINTENANCE, FR-6.8; ADR 0001's exception), against stand-ins for
# git, ansible-inventory and ansible-playbook: no play runs and no instance is reached. What the play itself does on an
# instance, killed after each step too, is ansible/tests/test_tunnel_maintenance.py's.
RSpec.describe Runs::MaintenanceJob do
  include_context "a tunnel with maintenance"

  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:epoch) { Time.zone.local(2026, 12, 22, 14, 2) }
  let(:worker_killed) { Class.new(Exception) } # rubocop:disable Lint/InheritException -- a kill is no StandardError

  before do
    travel_to(epoch)
    infrastructure_app!("hostilecity/op-works", actor: operator)
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: ssh_key, actor: operator) }
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => %w[tunnel-1 tunnel-2].to_h { [ "#{_1}.example.net", { "instance_tenant" => "edge", "instance_name" => _1, "cloudflare_tunnel_tunnel_name" => "edge" } ] } } }.to_json)
    record = %(ruby --disable-gems -rjson -e 'File.open("#{fake}/calls", "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..] }.to_json) }' -- "$(basename "$0")" "$@")
    { "git" => %(case "$1" in clone\) mkdir -p "$8/ansible" ;; rev-parse\) echo "#{'a' * 40}" ;; esac),
      "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => %(cat "#{fake}/out") }.each do |tool, body|
      fake.join(tool).write("#!/bin/sh\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    [ described_class, Runs::TunnelReadJob ].each { |job| stub_const("#{job}::WORKSPACES", -> { fake.join("runs") }) }
    stub_const("Runs::AnsibleWork::KNOWN_HOSTS", -> { fake.join("ssh/known_hosts") })
    routes!(tunnel, "app.example.net" => "web-1", "www.example.net" => "web-1", "shop.example.net" => "db-1")
    says("switched")
  end

  after { FileUtils.rm_rf(fake) }

  def calls(tool) = fake.join("calls").file? ? fake.join("calls").read.lines.map { JSON.parse(_1) }.select { _1["tool"] == tool }.map { _1["args"] } : []

  # What the play prints: its one line, or none.
  def says(outcome, why: nil, recap: "ok=6 changed=1 unreachable=0 failed=0")
    line = %(    "msg": #{"OP_WORKS_MAINTENANCE #{{ outcome:, why: }.compact.to_json}".to_json}\n) if outcome
    fake.join("out").write("ok: [tunnel-1.example.net] => {\n#{line}}\nPLAY RECAP ****\n#{%w[tunnel-1 tunnel-2].map { "#{_1}.example.net : #{recap}\n" }.join}")
  end

  def press(turn, name = "web-1", **) = MaintenanceRequest.new(name:, turn:, **).submit!(actor: operator)

  def work(*runs)
    runs.flatten.each { described_class.perform_now(_1.id) }
    runs.flatten.map(&:reload)
  end

  def switch(turn, name = "web-1", **) = work(press(turn, name, **)).last

  # A read of the tunnel, as the worker's minute finds it.
  def read(names, on: tunnel, **holds)
    travel 1.minute
    found!(on, names, **holds)
    Maintenance.read!(on, TunnelRead.for(on).vm["maintenance"])
  end

  def copy = Maintenance.find_by(instance: web)

  def audited = AuditEvent.where("action LIKE 'maintenance.%'").order(:id).pluck(:action, :target_label, :changeset)

  it "runs one play from main on the tunnel's instance alone, told the instance and the direction and nothing else" do
    run = switch("on")
    expect(run).to have_attributes(state: "succeeded", root: "edge", commit_sha: "a" * 40, summary: "web-1 is in maintenance on tunnel-1's tunnel.",
                                   parameters: { "tenant" => "edge", "instance" => "tunnel-1", "app" => "web-1", "turn" => "on" })
    play = calls("ansible-playbook").sole
    expect(play.first(5)).to eq([ "maintenance.yml", "--limit", "tunnel-1.example.net", "--extra-vars", { maintenance_app: "web-1", maintenance_turn: "on", maintenance_answer: nil, maintenance_renamed: [] }.to_json ])
    expect(play).not_to include("--check", "playbook.yml")
    expect(copy).to have_attributes(on: true, tunnels: [ tunnel.id ], changed_by_label: operator.email, changed_at: epoch)
    expect(status).to have_attributes(state: :on, hostnames: %w[app.example.net www.example.net])
    expect(audited).to eq([ [ "maintenance.turned_on", "web-1 in app", { "tunnel" => "tunnel-1", "hostnames" => %w[app.example.net www.example.net], "sends" => "the maintenance page", "run" => run.id } ] ])
    expect(Run.where(job_type: "tunnel_read").sole).to have_attributes(state: "queued", root: "edge") # a look at once

    travel 1.minute
    run = switch("off")
    expect(calls("ansible-playbook").last[4]).to eq({ maintenance_app: "web-1", maintenance_turn: "off", maintenance_answer: nil, maintenance_renamed: [] }.to_json)
    expect(run.summary).to eq("web-1 is out of maintenance on tunnel-1's tunnel.")
    expect(copy).to have_attributes(on: false, tunnels: [], changed_by_label: operator.email)
    expect(status.state).to eq(:off)
    expect(audited.map(&:first)).to eq(%w[maintenance.turned_on maintenance.turned_off])
  end

  # TUNNEL-ORIGIN-CERT: a route that came while it was in maintenance, whose certificate cloudflared wouldn't take.
  it "stays in maintenance when its app isn't ready to come back, and says why in the console's own words" do
    switch("on")
    travel 1.minute
    routes = [ { "hostname" => "app.example.net", "vm" => "web-1", "port" => 443, "scheme" => "https" } ]
    inventory = JSON.parse(fake.join("inventory.json").read)
    inventory["_meta"]["hostvars"]["tunnel-1.example.net"]["cloudflare_tunnel_routes"] = routes
    fake.join("inventory.json").write(inventory.to_json)
    says("origin")
    found = ->(hostname) { %(    "msg": #{"OP_WORKS_ORIGINS #{{ problems: [ { hostname:, problem: "name" } ] }.to_json}".to_json}\n) }
    play = fake.join("out").read
    { "app.example.net" => "web-1's certificate doesn't cover app.example.net. Add that name to it, then try again.", "x.example.net" => "web-1's certificate couldn't be checked. Read the log, then try again." }.each do |hostname, why|
      fake.join("out").write(found.(hostname) + play)
      run = switch("off")
      words = "Maintenance didn't turn off. #{why} Visitors still see the maintenance page."
      expect(run).to have_attributes(state: "failed", failure_reason: "not_switched", summary: words)
      expect(MaintenanceSwitch.new(run).words).to eq(words)
      expect(copy).to have_attributes(on: true, tunnels: [ tunnel.id ])
      travel 1.minute
    end
  end

  # MAINTENANCE-JSON: what visitors get goes along with the press, and is the console's once a tunnel has it.
  describe "with JSON" do
    let(:busy) { { "code" => 503, "body" => %({"error": "{{ soon }}"}) } }
    let(:other) { { "code" => 200, "body" => "[]" } }

    def json(answer) = { choice: "json", code: answer["code"], body: answer["body"] }

    def digest(answer) = MaintenanceAnswer.load(answer).digest

    it "gives the play the code and the JSON in base64, and nothing else of it, and remembers it for the next time" do
      run = switch("on", sends: json(busy))
      given = JSON.parse(calls("ansible-playbook").sole[4])
      expect(given["maintenance_answer"]).to eq("code" => 503, "body" => Base64.strict_encode64(busy["body"]))
      expect(calls("ansible-playbook").to_json).not_to include("soon")
      logged = run.log_lines.pluck(:text).join
      expect(logged).to include(%("maintenance_answer":{"code":503,"body":"…"}))
      expect(logged).not_to include(given["maintenance_answer"]["body"])
      expect(run.parameters.keys).to match_array(%w[tenant instance app turn])
      expect(copy).to have_attributes(on: true, answer: busy, last_json: busy)
      expect(status).to have_attributes(state: :on, json?: true)
      expect(audited.sole.last).to include("sends" => "JSON with code 503", "json" => busy["body"])
      expect(Maintenance.playbook_vars(%w[web-1 db-1])["cloudflare_tunnel_maintenance_answers"]).to eq("web-1" => given["maintenance_answer"])
      expect(Maintenance.playbook_vars(%w[db-1])["cloudflare_tunnel_maintenance_answers"]).to eq({}) # another tunnel's
      travel 1.minute
      switch("off")
      expect(copy).to have_attributes(on: false, answer: nil, last_json: busy)
    end

    it "is changed while it is on, with who turned it on kept, and is what it was when that fails" do
      switch("on", sends: json(busy))
      travel 1.minute
      run = press("on", sends: json(other)).sole
      expect(status.state).to eq(:changing)
      expect(copy.answer).to eq(busy) # until a tunnel has the new one
      expect(work(run).sole.summary).to eq("Visitors to web-1 get JSON with code 200 now.")
      expect(RunTitle.new(run.reload).to_s).to eq("Changed what visitors to web-1 get")
      expect(copy).to have_attributes(answer: other, changed_at: epoch)
      expect(status.state).to eq(:on)
      expect(audited.last).to match([ "maintenance.changed", "web-1 in app", a_hash_including("sends" => "JSON with code 200", "json" => "[]") ])

      travel 1.minute
      { "put_back" => "What visitors get didn't change.", "no_route" => "What visitors get didn't change: its route isn't live yet.", "unreadable" => "What visitors get didn't change: tunnel-1's own record of it can't be read." }.each do |outcome, words|
        says(outcome)
        expect(switch("on", sends: { choice: "page" }).summary).to eq(words)
        expect(status.state).to eq(:change_failed)
        expect(copy.answer).to eq(other)
      end
      travel 11.minutes
      found!(tunnel, [ "web-1" ], answers: { "web-1" => digest(other) })
      expect(status.state).to eq(:on)
      says("switched")
      switch("on", sends: { choice: "page" })
      expect(copy).to have_attributes(answer: nil, last_json: other)
      expect(status).to have_attributes(state: :on, json?: false)
    end

    it "is settled by the next read after a run that couldn't say, by what the tunnel sends" do
      switch("on")
      [ [ digest(other), "switched", other ], [ digest(other), "put_back", other ] ].each_with_index do |(found, outcome, sent), index|
        travel 1.minute
        says(nil)
        run = switch("on", sends: json(index.zero? ? other : busy))
        expect(status.state).to eq(:unknown)
        read([ "web-1" ], answers: { "web-1" => found })
        expect(MaintenanceSwitch.new(run.reload).outcome).to eq(outcome)
        expect(copy.answer).to eq(sent)
      end
      expect(audited.map(&:first)).to eq(%w[maintenance.turned_on maintenance.changed])
    end

    it "isn't on as asked where a tunnel sends something else" do
      switch("on", sends: json(busy))
      [ { answers: {} }, { answers: { "web-1" => digest(other) } }, { answers: { "web-1" => digest(busy) }, wrong: [ "web-1" ] } ].each do |found|
        travel 1.minute
        found!(tunnel, [ "web-1" ], **found)
        expect(status.state).to eq(:other)
      end
      found!(tunnel, [ "web-1" ], answers: { "web-1" => digest(busy) })
      expect(status.state).to eq(:on)
    end

    it "isn't a new instance's, once it has the name" do
      switch("on", sends: json(busy))
      Maintenance.end_for_new!("web-1")
      expect(copy.last_json).to be_nil
      expect(switches.last.maintenance).not_to have_key("answer")
    end
  end

  it "is switched even when the read after it can't start: the next one is within five minutes" do
    allow(Runs).to receive(:read_tunnel!).and_raise(ActiveRecord::ConnectionTimeoutError)
    expect(switch("on").state).to eq("succeeded")
    expect(status.state).to eq(:on)
  end

  it "takes a turn with everything else that runs on the tunnel's instance" do
    run = press("on").sole
    key = ->(job_class, id) { job_class.new(id).concurrency_key.split("/").last }
    expect(key.(described_class, run.id)).to eq("ansible:tunnel-1")
    other = Runs.read_tunnel!(tenant: "edge", name: "tunnel-1", actor: operator)
    expect(key.(Runs::TunnelReadJob, other.id)).to eq("ansible:tunnel-1")
  end

  describe "a switch that didn't work" do
    it "says what visitors see, and leaves the console's copy off, so no other tunnel gets the page from it" do
      { "put_back" => "Maintenance didn't turn on. Visitors still get the app.", "no_route" => "Maintenance didn't turn on: its route isn't live yet.",
        "unreadable" => "Maintenance didn't turn on: tunnel-1's own record of it can't be read. Visitors still get the app." }.each do |outcome, words|
        travel 1.minute
        says(outcome, why: "the tunnel didn't connect")
        run = switch("on")
        expect(run).to have_attributes(state: "failed", failure_reason: "not_switched", summary: words)
        expect(run.log_lines.pluck(:text)).to include("The instance said: the tunnel didn't connect.")
        expect(status.state).to eq(:on_failed)
        expect(copy).to have_attributes(on: false, tunnels: [])
        expect(Maintenance.names).to eq([])
      end
      expect(audited).to be_empty
    end

    it "keeps it on when it didn't turn off" do
      on!(at: 1.hour.ago)
      says("put_back")
      expect(switch("off").summary).to eq("Maintenance didn't turn off. Visitors still see the maintenance page.")
      expect(status.state).to eq(:off_failed)
      expect(copy).to have_attributes(on: true, tunnels: [ tunnel.id ])
    end

    it "changed nothing when the instance couldn't be reached at all" do
      says(nil, recap: "ok=0 changed=0 unreachable=1 failed=0")
      expect(switch("on")).to have_attributes(failure_reason: "not_switched", summary: "Maintenance didn't turn on: tunnel-1 can't be reached.")
      expect(status.state).to eq(:on_failed)
      expect(copy.on).to be(false)
    end

    it "doesn't say what isn't known: lost midway, no line, or one it doesn't know" do
      [ [ nil, "ok=3 changed=0 unreachable=1 failed=0" ], [ nil, "ok=3 changed=1 unreachable=0 failed=1" ], [ "splendid", "ok=6 changed=1 unreachable=0 failed=0" ], [ "unknown", "ok=6 changed=1 unreachable=0 failed=0" ] ].each do |outcome, recap|
        travel 1.minute
        says(outcome, recap:)
        run = switch("on")
        expect(run).to have_attributes(state: "failed", failure_reason: "switch_not_known", summary: "The console can't tell what visitors see now.")
        expect(status.state).to eq(:unknown)
      end
      expect(audited).to be_empty
    end

    it "says the tunnel is down, and settles what is so once it is back" do
      says("tunnel_down")
      expect(switch("on")).to have_attributes(failure_reason: "tunnel_down", summary: "tunnel-1's tunnel is down, and every site on it.")
      expect(status.state).to eq(:tunnel_down)
      read([], ready: false)
      expect(copy.on).to be(true) # not certain yet
      read([])
      expect(status.state).to eq(:on_failed)
      expect(copy.on).to be(false)
    end

    it "goes by what the tunnel showed before, not by the console's copy, when nothing changed" do
      found!(tunnel, [ "web-1" ], at: 1.minute.ago) # the console has it off, as after its database was restored
      expect(status.state).to eq(:differ)
      says(nil, recap: "ok=0 changed=0 unreachable=1 failed=0")
      switch("on")
      expect(status).to have_attributes(state: :differ, there?: true) # visitors never got the app
    end
  end

  # A kill ends the process: nothing of the run's code goes on, and a minute or two later it is found interrupted.
  describe "a worker killed" do
    def killed(run, at)
      allow_any_instance_of(described_class).to receive(:read_after)
      allow_any_instance_of(described_class).to receive(at).and_raise(worker_killed)
      expect { described_class.perform_now(run.id) }.to raise_error(worker_killed)
      travel 2.minutes
      Runs.recover_interrupted!
      run.reload
    end

    it "before the play changed nothing, and the console's copy is off again" do
      run = killed(press("on").sole, :clone)
      expect(run).to have_attributes(state: "failed", failure_reason: "interrupted")
      expect(calls("ansible-playbook")).to be_empty
      expect(status.state).to eq(:on_failed)
      expect(copy.on).to be(false)
    end

    it "during or after the play isn't known, and the next read settles it, on or off, with who asked" do
      run = killed(press("on").sole, :playbook)
      expect(status.state).to eq(:unknown)
      expect(RunTitle.new(run).to_s).to eq("Turn on maintenance for web-1")
      expect(copy).to have_attributes(on: true, tunnels: []) # a first route meanwhile goes to the page, never to the app
      read([ "web-1" ], loaded: false) # the configuration is written, cloudflared still runs the old one
      expect(status.state).to eq(:unknown)
      expect(audited).to be_empty
      read([ "web-1" ])
      expect(status.state).to eq(:on)
      expect(copy).to have_attributes(on: true, tunnels: [ tunnel.id ], changed_by_label: operator.email)
      expect(audited).to eq([ [ "maintenance.turned_on", "web-1 in app", { "tunnel" => "tunnel-1", "hostnames" => %w[app.example.net www.example.net], "sends" => "the maintenance page", "run" => run.id } ] ])
      read([ "web-1" ])
      expect(audited.size).to eq(1) # once
    end

    it "while turning off keeps saying that it isn't known until a read, whichever way it went" do
      on!(at: 1.hour.ago)
      killed(press("off").sole, :found)
      expect(status.state).to eq(:unknown)
      read([ "web-1" ])
      expect(status.state).to eq(:off_failed)
      expect(copy.on).to be(true)
      killed(press("off").sole, :found)
      read([])
      expect(status.state).to eq(:off)
      expect(copy.on).to be(false)
      expect(audited.map(&:first)).to eq(%w[maintenance.turned_off])
    end

    it "after the play said so, with the run not ended, is what the play said" do
      run = press("on").sole
      allow_any_instance_of(Run).to receive(:finish!).and_raise(worker_killed)
      expect { described_class.perform_now(run.id) }.to raise_error(worker_killed)
      RSpec::Mocks.space.reset_all
      travel 2.minutes
      Runs.recover_interrupted!
      expect(run.reload.failure_reason).to eq("interrupted")
      expect(status.state).to eq(:on)
      expect(copy.tunnels).to eq([ tunnel.id ])
    end

    it "before it took the job, once the queue lost it, turned nothing on" do
      run = press("on").sole
      expect(status.state).to eq(:turning_on)
      allow(Runs).to receive(:job_lost?).and_return(true)
      expect(Runs.recover_interrupted!).to eq(1)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "not_queued")
      expect(status.state).to eq(:on_failed)
      expect(copy.on).to be(false)
    end

    it "on one of two tunnels keeps the copy on while that one isn't known, though the other didn't come on" do
      second = instance!("tunnel-2", tenant: "edge")
      routes!(second, "www2.example.net" => "web-1")
      first, last = press("on")
      killed(first, :found)
      last.update_columns(created_at: Time.current)
      allow_any_instance_of(described_class).to receive(:found).and_return([ "put_back", nil ])
      work(last)
      expect(last.failure_reason).to eq("not_switched")
      expect(Maintenance.names).to eq([ "web-1" ])
      read([])
      expect(Maintenance.names).to eq([])
    end

    it "with no GitHub to read main from, turned nothing on either" do
      allow_any_instance_of(described_class).to receive(:clone).and_raise(Runs::Failure.new("error", "GitHub didn't answer."))
      switch("on")
      expect(status.state).to eq(:on_failed)
      expect(copy.on).to be(false)
    end
  end

  # A worker that was down: a press stands for as long as a reboot's.
  describe "a switch that waited too long" do
    def ends_late(run)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "not_switched")
      expect(calls("ansible-playbook")).to be_empty
    end

    it "is ended by the recovery, and by the worker that takes it first, and the console's copy is off again" do
      [ ->(_) { expect(Runs.recover_interrupted!).to eq(1) }, ->(run) { work(run) } ].each do |by|
        run = press("on").sole
        travel MaintenanceSwitch::STANDS_FOR
        expect(Runs.recover_interrupted!).to eq(0)
        expect(status.state).to eq(:turning_on)
        travel 1.second
        by.call(run)
        ends_late(run)
        expect(run.summary).to eq("Maintenance didn't turn on: it waited too long. Visitors still get the app.")
        expect(status.state).to eq(:on_failed)
        expect(Maintenance.names).to eq([])
        expect(copy.on).to be(false)
      end
      expect(audited).to be_empty
    end

    it "leaves the copy on for one that didn't turn off, though no read has shown yet that it came on" do
      Maintenance.wanted!(web)
      press("off")
      travel MaintenanceSwitch::STANDS_FOR + 1.second
      Runs.recover_interrupted!
      expect(Maintenance.names).to eq([ "web-1" ])
    end

    it "leaves one that didn't turn off as it is, on the page and in the console's copy" do
      on!(at: 1.hour.ago)
      [ ->(_) { Runs.recover_interrupted! }, ->(run) { work(run) } ].each do |by|
        run = press("off").sole
        travel MaintenanceSwitch::STANDS_FOR + 1.second
        found!(tunnel, [ "web-1" ], at: 1.minute.ago)
        by.call(run)
        ends_late(run)
        expect(run.summary).to eq("Maintenance didn't turn off: it waited too long. Visitors still see the maintenance page.")
        expect(status.state).to eq(:off_failed)
        expect(copy).to have_attributes(on: true, tunnels: [ tunnel.id ])
        expect(Maintenance.names).to eq([ "web-1" ]) # a first route elsewhere goes to the page too
      end
    end
  end

  # Two that lock them the other way round could wait for each other for good.
  it "locks its run first and the instance's name after it, in every transaction that has both" do
    orders = lambda do |&work|
      all, seen, depth = [], [], 0
      note = lambda do |*, payload|
        case payload[:sql]
        when /\ASAVEPOINT/ then depth += 1
        when /\A(?:RELEASE|ROLLBACK TO) SAVEPOINT/
          depth -= 1
          (all << seen.uniq) && seen = [] if depth.zero?
        when /pg_advisory_xact_lock.*maintenance:web-1/ then seen << :name if depth.positive?
        when /FROM "runs".*FOR UPDATE/, /\AUPDATE "runs"/ then seen << :run if depth.positive?
        end
      end
      ActiveSupport::Notifications.subscribed(note, "sql.active_record", &work)
      all.select { _1.size == 2 }.uniq
    end
    run = press("on").sole
    says("unknown")
    expect(orders.() { work(run) }).to eq([ %i[run name] ]) # its end
    expect(orders.() { read([ "web-1" ]) }).to eq([ %i[run name] ]) # what a read settles
    says("put_back")
    run = press("on").sole
    expect(orders.() { work(run) }).to eq([ %i[run name] ])
    travel 1.minute
    press("on")
    travel MaintenanceSwitch::STANDS_FOR + 1.second
    expect(orders.() { Runs.recover_interrupted! }).to eq([ %i[run name] ])
  end

  describe "two switches on one tunnel" do
    let!(:db) { instance!("db-1") }

    it "each change their own name, whichever ends last, both on or one on and one off" do
      one, two = press("on"), press("on", "db-1")
      work(two, one)
      expect([ status.state, status("db-1").state ]).to eq(%i[on on])
      expect(Maintenance.names).to eq(%w[db-1 web-1])
      travel 1.minute
      work(press("off"), press("on", "db-1"))
      expect([ status.state, status("db-1").state ]).to eq(%i[off on])
      expect(calls("ansible-playbook").map { JSON.parse(_1[4]).values.first(2).join(" ") }).to eq([ "db-1 on", "web-1 on", "web-1 off", "db-1 on" ])
    end

    it "goes by the last press for one instance pressed twice" do
      work(press("on"), press("off"))
      expect(status.state).to eq(:off)
      expect(copy).to have_attributes(on: false, tunnels: [])
    end
  end

  describe "an instance on two tunnels" do
    let!(:second) { instance!("tunnel-2", tenant: "edge") }

    before { routes!(second, "www2.example.net" => "web-1") }

    it "is one press with a run for each, and is on where it came on" do
      runs = press("on")
      expect(runs.map { _1.parameters["instance"] }).to eq(%w[tunnel-1 tunnel-2])
      expect(runs.map { MaintenanceSwitch.new(_1).press }.uniq.size).to eq(1)
      work(runs.first)
      expect(status.state).to eq(:turning_on)
      says(nil, recap: "ok=0 changed=0 unreachable=1 failed=0")
      work(runs.last)
      expect(status).to have_attributes(state: :partly, hostnames: %w[app.example.net www.example.net])
      expect(status.left_out.flat_map(&:hostnames)).to eq([ "www2.example.net" ])
      expect(copy).to have_attributes(on: true, tunnels: [ tunnel.id ])

      travel 1.minute
      says("switched")
      work(press("off"))
      expect(status.state).to eq(:off)
      expect(audited.last).to match([ "maintenance.turned_off", "web-1 in app", hash_including("tunnel" => "tunnel-2") ])
    end

    it "stays wanted while the second is still to come on, though the first didn't" do
      first, last = press("on")
      says("put_back")
      work(first)
      expect(Maintenance.names).to eq([ "web-1" ]) # a first route meanwhile still goes to the page
      work(last)
      expect(Maintenance.names).to eq([])
      expect(status.state).to eq(:on_failed)
    end

    it "is off only once no tunnel has it" do
      on!(web, tunnel, second, at: 1.hour.ago)
      first, last = press("off")
      work(first)
      expect(copy).to have_attributes(on: true, tunnels: [ second.id ])
      says("put_back")
      work(last)
      expect(copy.on).to be(true)
      expect(status.state).to eq(:off_failed)
    end
  end
end
