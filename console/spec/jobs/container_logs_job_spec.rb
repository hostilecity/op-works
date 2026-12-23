require "rails_helper"

# A container's logs (SERVICE-TABS-DOCKER): what the instance's own script and the worker hide, and that the lines reach
# the page that asked and nothing else. ssh, sudo and docker are stand-ins on the tool path; the script is the real one,
# run by this machine's python3 as the instance would. No Docker is used.
RSpec.describe Runs::ContainerLogsJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:marker) { "MARKER-#{SecureRandom.hex(6)}" }
  let!(:web) { Instance.create!(tenant: "legacy/fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true, power_state: "on", dns_name: "web-1.example.net", observed_at: Time.current) }

  def access! = Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: key, actor: operator) }

  def tool(name, body)
    fake.join(name).write("#!/bin/sh\n#{body}\n")
    fake.join(name).chmod(0o755)
  end

  # docker's answers: the container's environment, and its log as docker logs --timestamps prints it.
  def container(env: [], log: [], raw: nil)
    fake.join("env").write(env.to_json)
    fake.join("log").binwrite(raw || log.map { |text| "2026-12-23T14:01:58.123456789Z #{text}\n" }.join)
  end

  def start(ask, lines: 200) = Runs.start!(job_type: "container_logs", actor: operator, parameters: { tenant: "legacy/fleet", instance: "web-1", container: "shop-web-1", lines:, ask: })

  # As the page's request and the worker would: [ what the page got, the run ].
  def read(lines: 200)
    run = nil
    text = SealedHandover.ask(wait: 5) { |ask| described_class.perform_now((run = start(ask, lines:)).id); -> { !run.reload.finished? } }
    [ text && JSON.parse(text), run.reload ]
  end

  def texts(...) = read(...).first.fetch("lines").map(&:last)

  before do
    access!
    stub_const("Runs::AnsibleWork::KNOWN_HOSTS", -> { fake.join("known/hosts") })
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    tool("ssh", %(printf '%s\\n' "$@" > "#{fake}/ssh-args"\nfor last; do :; done\n[ -f "#{fake}/down" ] && exit 255\nprintf '%s\\n' "$last" > "#{fake}/asked"\neval "$last"))
    tool("sudo", %([ "$1" = -n ] && shift\nexec "$@"))
    tool("docker", <<~SH)
      echo "$@" >> "#{fake}/docker-calls"
      case "$1 $2" in
        "info "*) [ ! -f "#{fake}/docker-down" ] ;;
        "container inspect") [ -f "#{fake}/env" ] && cat "#{fake}/env" ;;
        "container logs") tail -n "$5" "#{fake}/log" ;;
      esac
    SH
  end

  after { FileUtils.rm_rf(fake) }

  it "gives the last lines to the page that asked, and says and audits how many" do
    container(log: Array.new(300) { "line #{_1}" })
    answer, run = read
    expect(answer).to eq("lines" => (100..299).map { [ "2026-12-23T14:01:58", "line #{_1}" ] }, "more" => false)
    expect(run).to have_attributes(state: "succeeded", summary: "Read 200 lines. They aren't kept.")
    expect(run.log_lines.pluck(:text)).to eq([ "Read 200 lines. They aren't kept." ])
    expect(AuditEvent.find_by!(action: "container.logs_shown")).to have_attributes(actor_label: operator.email, changeset: { "instance" => "web-1", "container" => "shop-web-1", "lines" => 200 })
    expect(fake.join("docker-calls").read.lines(chomp: true)).to eq([ "container inspect --format {{json .Config.Env}} shop-web-1", "container logs --timestamps --tail 200 shop-web-1" ])
  end

  describe "what is hidden" do
    it "hides the container's own secrets on the instance, in every form, so not even ssh carries them" do
      container(env: [ "DB_PASSWORD=pa ss/w+rd!", "SECRET_KEY_BASE=sup3rsecret", "DATABASE_URL=postgres://shop:hunter2hunter@db/shop", "RAILS_ENV=production", "API_KEY=short", "MULTI_KEY=first-line\\nx" ],
                log: [ "it is pa ss/w+rd! here", "q=pa+ss%2Fw%2Brd%21", "x #{Base64.strict_encode64('sup3rsecret')}", "says hunter2hunter", "production short" ])
      sent = nil
      allow(JSON).to receive(:parse).and_wrap_original { |original, text, *rest, **options| sent ||= text if text.to_s.start_with?('{"lines"'); original.call(text, *rest, **options) }
      expect(texts).to eq([ "it is [hidden] here", "q=[hidden]", "x [hidden]=", "says [hidden]", "production short" ])
      expect(sent).to be_present
      expect(sent).not_to match(/pa ss|hunter2|sup3r/)
    end

    it "hides every service secret the console has, and refuses when one can't be opened" do
      ServiceSecret.put!(name: "SMTP_LOGIN", value: "plainwords9", actor: operator)
      container(log: [ "sent plainwords9 to it" ])
      expect(texts).to eq([ "sent [hidden] to it" ])
      ServiceSecret.sole.update_columns(box: "OWC1broken".b)
      answer, run = read
      expect(answer).to eq("error" => "secret")
      expect(run).to have_attributes(state: "failed", summary: start_with("A service secret can't be opened"))
    end

    it "hides a secret that a cut line would have shown in part" do
      ServiceSecret.put!(name: "SMTP_LOGIN", value: "plainwords9", actor: operator)
      container(env: [ "APP_SECRET=own-secret-value" ], log: [ "#{'a ' * 1996}plainwords9 end", "#{'a ' * 3996}own-secret-value end", "#{'b ' * 1990}token=abcdefghijklmnop" ])
      first, second, third = texts
      expect([ first, second, third ].map(&:length)).to all(be <= 4_000)
      expect(first).to end_with("a [hidden]").or end_with("a [hidden")
      expect("#{first}#{second}#{third}").not_to match(/plain|own-sec|abcd/)
    end

    it "hides the end of a line that was cut in the middle of one, which hiding what is before it brings into view" do
      long = "k3y-" + "q" * 296 # each of the 18 before it leaves 8 characters of its 300, so what was at 8,000 is at 2,744
      ServiceSecret.put!(name: "SMTP_LOGIN", value: long, actor: operator)
      ServiceSecret.put!(name: "OTHER_LOGIN", value: "plainwords9 with an end", actor: operator)
      container(log: [ "#{"#{long} " * 18}#{'a ' * 1284}plainwords9 with an end" ])
      line = texts.sole
      expect(line).to start_with("[hidden] [hidden]").and end_with("a a ")
      expect(line.length).to eq(2_744 - 512)
      expect(line).not_to match(/plain|k3y|qqq/)
      own = "own-secret-value-#{'z' * 200}"
      container(env: [ "APP_SECRET=#{own}" ], log: [ "#{"#{own} " * 301}#{'b ' * 90}#{own} end" ])
      expect(texts.sole).not_to match(/own-|zzz/)
    end

    it "drops as much of a cut line as the longest secret, when that is more than 512 characters" do
      long = "l0ng-#{'v.' * 447}v" # no shape of a secret's own; as base64, 1,200
      ServiceSecret.put!(name: "BIG_LOGIN", value: long, actor: operator)
      container(log: [ "#{"#{long} " * 5}#{'c ' * 1300}#{long} end" ]) # 7,105 before the last, of which 895 characters are read
      line = texts.sole
      expect(line).to start_with("[hidden] [hidden]").and end_with("c c ")
      expect(line).not_to match(/l0ng|v\.v/)
      expect(line.length).to eq(5 * 9 + 2_600 + 895 - 1_200)
    end

    it "carries a full 512 KB of what JSON would write longest" do
      container(log: Array.new(1_000) { "<&>" * 170 })
      answer, run = read(lines: 1_000)
      expect(answer["lines"].size).to be > 900
      expect(run.state).to eq("succeeded")
    end

    it "finds one that colour codes would split" do
      container(env: [ "APP_SECRET=own-secret-value" ], log: [ "own-\e[31msecret\e[0m-value \e]0;t\a." ])
      expect(texts).to eq([ "[hidden] ." ])
    end
  end

  describe "how much" do
    it "keeps the newest 512 KB, and says older ones are missing" do
      container(log: Array.new(1_000) { "#{_1} #{'word ' * 400}" })
      answer, = read(lines: 1_000)
      expect(answer["more"]).to be(true)
      expect(answer["lines"].sum { _1.last.bytesize }).to be_between(400.kilobytes, 512.kilobytes)
      expect(answer["lines"].last.last).to start_with("999 ")
    end

    it "takes bytes that are no text, very long lines and an empty log" do
      container(raw: "2026-12-23T14:01:58.1Z caf\xE9 \x00ok\n2026-12-23T14:01:59.1Z #{'z ' * 200_000}\n2026-12-23T14:02:00.1Z last\n".b)
      lines = texts
      expect(lines.size).to eq(3)
      expect(lines.first).to eq("caf\u{FFFD} ok")
      expect(lines.last).to eq("last")
      container(log: [])
      expect(read.first).to eq("lines" => [], "more" => false)
    end
  end

  it "says why there are none" do
    container
    { "gone" => -> { fake.join("env").delete }, "docker" => -> { fake.join("docker-down").write("") }, "unreached" => -> { fake.join("down").write("") } }.each do |why, happens|
      happens.call
      answer, run = read
      expect(answer).to eq("error" => why)
      expect(run).to have_attributes(state: "failed", failure_reason: "error")
      expect(run.summary).to eq({ "gone" => "shop-web-1 isn't on web-1 now.", "docker" => "Docker isn't running on web-1.", "unreached" => "web-1 can't be reached." }.fetch(why))
    end
  end

  it "says that Instance access isn't set up or its key can't be opened, and when the instance has no name or the command didn't finish" do
    container(log: [ "a" ])
    tool("sudo", "exit 1")
    expect(read.first).to eq("error" => "logs")
    tool("ssh", "head -c #{9.megabytes} /dev/zero")
    expect(read.first).to eq("error" => "unreached") # stopped at 8 MB
    web.update!(dns_name: nil)
    expect(read.first).to eq("error" => "unreached")
    allow_any_instance_of(Integration).to receive(:credential).and_raise(CredentialBox::Unreadable)
    expect(read.first).to eq("error" => "access")
    allow_any_instance_of(Integration).to receive(:set_up?).and_return(false)
    expect(read.first).to eq("error" => "access")
  end

  it "ends as interrupted when the worker stops, and says when PostgreSQL's notifications are backed up" do
    container(log: [ "a" ])
    allow(SealedHandover).to receive(:deliver).and_raise(SealedHandover::Busy)
    expect(read.last).to have_attributes(state: "failed", failure_reason: "error")
    expect(Run.last.log_lines.last.text).to eq("Failed: PostgreSQL's notifications are backed up: try again later.")
    allow_any_instance_of(Runs::Command).to receive(:run).and_raise(Runs::Failure.new("interrupted", "the worker stopped ssh"))
    expect(read.last).to have_attributes(state: "failed", failure_reason: "interrupted")
  end

  it "names the instance to ssh after its options, and takes a new key on trust only where none was pinned" do
    container(log: [ "a" ])
    read
    args = fake.join("ssh-args").read.lines(chomp: true)
    expect(args[args.index("--") + 1]).to eq("web-1.example.net")
    expect(args.index("--")).to be > args.rindex("-o")
    expect(args).to include("StrictHostKeyChecking=accept-new")
  end

  # The same rule as every sign-in's (Runs::HostKeyRule).
  it "doesn't sign in while a change of its DNS name is unfinished, and takes only the pinned key after one" do
    container(log: [ "a" ])
    renamed = ChangeRequest.new(root: "legacy/fleet", title: "Change web-1's DNS name", kind: "rename", renamed_from: "web-1", state: "rejected", target_path: Generated::Writer.path_for("legacy/fleet", "web-1"),
                                rename_facts: { "dns" => [ "old.example.net", "web-1.example.net" ] }, files: [ { "write" => { "name" => "web-1" } } ], **ChangeRequest.requested_by(Audit::SYSTEM))
    renamed.save!(validate: false) # merged by hand on GitHub, which the console hasn't seen
    answer, run = read
    expect(answer).to eq("error" => "renaming")
    expect(run.summary).to eq("Finish web-1's rename first.")
    expect(fake.join("ssh-args")).not_to exist

    renamed.update_columns(state: "applied", rename_step: "done", merge_sha: "d" * 40, merged_at: Time.current)
    expect(texts).to eq([ "a" ])
    expect(fake.join("ssh-args").read).to include("StrictHostKeyChecking=yes")
  end

  it "reads nothing for a page that no longer waits" do
    container(log: [ marker ])
    run = start("#{'a' * 32}:#{Base64.strict_encode64('k' * 32)}")
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused")
    expect(fake.join("docker-calls")).not_to exist
  end

  describe "where the lines may never be" do
    let(:logged) { StringIO.new }

    def everywhere
      connection = ApplicationRecord.connection
      rows = connection.tables.flat_map { |table| connection.select_values("SELECT t::text FROM #{connection.quote_table_name(table)} t") }.join("\n")
      files = [ fake.join("asked"), fake.join("docker-calls"), *Dir.glob("#{Dir.tmpdir}/shell*/**/*").map { Pathname(_1) } ].select { _1.file? }.map(&:read).join
      "#{rows}\n#{logged.string}\n#{files}"
    end

    before do
      Rails.logger.broadcast_to(ActiveSupport::Logger.new(logged)) if Rails.logger.respond_to?(:broadcast_to)
      container(log: [ marker ])
    end

    it "are in no table, log or file once shown" do
      expect(texts).to eq([ marker ])
      expect(everywhere).to include("container.logs_shown") # what it looks through does have the run
      Rails.logger.info("seen by the search")
      expect(everywhere).to include("seen by the search")
      expect(everywhere).not_to include(marker)
    end

    it "nor when the run fails after it read them, its error reported without them" do
      reported = []
      allow(Rails.error).to receive(:report) { |error, **rest| reported << error << rest }
      allow(SealedHandover).to receive(:deliver).and_raise(PG::ConnectionBad, "connection lost")
      answer, run = read
      expect(answer).to be_nil
      expect(run).to have_attributes(state: "failed")
      expect(reported).not_to be_empty
      expect("#{reported.map { [ _1.try(:message), _1.try(:cause).try(:message), _1.inspect ].join }.join} #{everywhere}").not_to include(marker)
    end

    it "nor when what came isn't what the script prints" do
      tool("docker", %(echo '{"lines": #{marker}'))
      tool("sudo", %(echo '{"lines": #{marker}'))
      answer, = read
      expect(answer).to eq("error" => "logs")
      expect(everywhere).not_to include(marker)
    end

    it "nor when the page is gone by then, or the worker is killed" do
      allow(SealedHandover).to receive(:waiting?).and_return(true)
      run = start("#{'a' * 32}:#{Base64.strict_encode64(OpenSSL::PKey.generate_key('X25519').raw_public_key)}")
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused")

      killed = Class.new(Exception) # rubocop:disable Lint/InheritException -- a kill is no StandardError
      allow(SealedHandover).to receive(:deliver).and_raise(killed)
      other = start("#{'b' * 32}:#{Base64.strict_encode64('k' * 32)}")
      expect { described_class.perform_now(other.id) }.to raise_error(killed)
      travel(2.minutes) { Runs.recover_interrupted! }
      expect(other.reload.failure_reason).to eq("interrupted")
      expect(everywhere).not_to include(marker)
    end
  end
end
