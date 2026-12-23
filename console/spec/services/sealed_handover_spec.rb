require "rails_helper"

# The hand-over of what may be kept nowhere in a readable form (SERVICE-TABS-DOCKER). The worker is another process here,
# as in production, and PostgreSQL's own files are searched where this machine lets the spec read them.
RSpec.describe SealedHandover do
  let(:marker) { "MARKER#{SecureRandom.hex(12)}" }
  let(:asked) { [] }

  def usage = ApplicationRecord.connection.select_value("SELECT pg_notification_queue_usage()").to_f

  # A process with a connection of its own, on the test's database, running code.
  def process(code)
    IO.popen([ { "RAILS_ENV" => "test" }, RbConfig.ruby, Rails.root.join("bin/rails").to_s, "runner", code ], "r+", err: File::NULL)
  end

  def deliver(ask, text)
    Thread.new { Rails.application.executor.wrap { described_class.deliver(ask, text) } }
  end

  def tables_with(words)
    ApplicationRecord.connection.tables.select { |table| ApplicationRecord.connection.select_value("SELECT EXISTS (SELECT 1 FROM #{ApplicationRecord.connection.quote_table_name(table)} t WHERE t::text LIKE '%#{words}%')") }
  end

  it "gives the text to the request that asked, with a key of its own each time" do
    2.times do
      expect(described_class.ask { |ask| asked << ask; deliver(ask, "#{marker} é"); -> { true } }).to eq("#{marker} é")
    end
    expect(asked.map { _1.split(":").last }.uniq.size).to eq(2)
    expect(asked).to all(match(described_class::ASK))
  end

  it "carries 2 MB in order, and refuses more" do
    text = SecureRandom.base64(2.megabytes).first(2.megabytes)
    expect(described_class.ask { |ask| deliver(ask, text); -> { true } } == text).to be(true)
    expect { described_class.deliver("#{'a' * 32}:#{Base64.strict_encode64('k' * 32)}", "#{text}x") }.to raise_error(described_class::TooLong)
  end

  it "gives nothing when the run ended without an answer, or none came in time" do
    stub_const("SealedHandover::LATE", 0.1)
    expect(described_class.ask { -> { false } }).to be_nil
    expect(described_class.ask(wait: 0.2) { -> { true } }).to be_nil
  end

  it "takes what comes a little after the run ended" do
    late = ->(ask) { Thread.new { sleep 2.2; described_class.deliver(ask, marker) } }
    expect(described_class.ask { |ask| late.(ask); -> { false } }).to eq(marker)
  end

  it "takes what came just as the run ended" do
    expect(described_class.ask { |ask| described_class.deliver(ask, marker); -> { false } }).to eq(marker)
  end

  it "lets one request wait at a time, and the next once it is done, however it ended" do
    described_class.ask(wait: 0.1) do
      expect { described_class.ask { raise "never asked" } }.to raise_error(described_class::Busy)
      -> { true }
    end
    expect { described_class.ask { raise Runs::Refused.new("job_type" => "no") } }.to raise_error(Runs::Refused)
    expect(described_class.ask(wait: 0.1) { -> { true } }).to be_nil
  end

  it "can't be opened with another request's key" do
    other = Base64.strict_encode64(OpenSSL::PKey.generate_key("X25519").raw_public_key)
    expect do
      described_class.ask { |ask| described_class.deliver("#{ask.split(':').first}:#{other}", marker); -> { true } }
    end.to raise_error(CredentialBox::Unreadable) { |error| expect(error.message).not_to include(marker) }
  end

  it "sends nothing once nobody waits, or while the queue fills up" do
    described_class.ask(wait: 0.1) { |ask| asked << ask; expect(described_class.waiting?(ask)).to be(true); -> { true } }
    expect(described_class.waiting?(asked.first)).to be(false)
    expect { described_class.deliver(asked.first, marker) }.to raise_error(described_class::Gone)

    stub_const("SealedHandover::QUEUE_FULL", -1)
    described_class.ask(wait: 0.1) { |ask| expect { described_class.deliver(ask, marker) }.to raise_error(described_class::Busy); -> { true } }
  end

  describe "with the asking side in a process of its own" do
    it "frees the lock when that process is killed, so nothing is sent and the queue doesn't grow" do
      web = process('SealedHandover.ask { |ask| $stdout.puts(ask); $stdout.flush; -> { true } }')
      ask = web.gets.chomp
      expect(described_class.waiting?(ask)).to be(true)
      before = usage
      Process.kill("KILL", web.pid)
      web.close
      deadline = 5.seconds.from_now
      sleep 0.05 while described_class.waiting?(ask) && Time.current < deadline
      20.times { expect { described_class.deliver(ask, marker * 1_000) }.to raise_error(described_class::Gone) }
      expect(usage).to be <= before
    end
  end

  describe "with the worker in a process of its own" do
    # A marker the worker makes: this process learns it from the hand-over alone.
    let(:worker) { 'ask = $stdin.gets.chomp; SealedHandover.deliver(ask, "MARK" + "ER" + "x" * 20_000 + SecureRandom.hex(12) + "y" * 20_000)' }

    # [ what only the worker knew, a stretch of what was sent, what this side logged ]
    def handed_over
      logged = StringIO.new
      allow(Rails).to receive(:logger).and_return(ActiveSupport::Logger.new(logged))
      sealed = nil
      open = CredentialBox.method(:open)
      allow(CredentialBox).to receive(:open) { |box, **rest| sealed = Base64.strict_encode64(box); open.call(box, **rest) }
      other = process(worker)
      text = described_class.ask { |ask| other.puts(ask); other.flush; -> { true } }
      other.close
      expect(text).to start_with("MARKER")
      [ text[/\h{24}/], sealed[200, 60], logged.string ]
    end

    it "leaves the text in no table and no log" do
      secret, sealed, logged = handed_over
      [ secret, sealed ].each { |words| expect(tables_with(words)).to be_empty }
      expect(logged).not_to include(secret)
    end

    it "leaves it in no dump" do
      secret, sealed, = handed_over
      dump = begin
        IO.popen([ "pg_dump", "--dbname", ENV["DATABASE_URL"] || ApplicationRecord.connection.current_database ], err: File::NULL, &:read).b
      rescue Errno::ENOENT
        ""
      end
      skip "no pg_dump here that can read this server" unless dump.include?("PostgreSQL database dump complete")
      expect(dump).not_to include(secret)
      expect(dump).not_to include(sealed)
    end

    it "leaves it in no file of PostgreSQL's, and what was sent only in its queue" do
      folder = ApplicationRecord.connection.select_value("SELECT setting FROM pg_settings WHERE name = 'data_directory'")
      skip "PostgreSQL's files can't be read from here" unless folder && File.readable?(File.join(folder, "PG_VERSION"))
      secret, sealed, = handed_over
      ApplicationRecord.connection.execute("CHECKPOINT")
      files = Dir.glob("#{folder}/**/*").select { File.file?(_1) && File.readable?(_1) }
      holding = ->(words) { files.select { |file| File.binread(file).include?(words) rescue false }.map { _1.delete_prefix("#{folder}/") } }
      expect(holding.(secret)).to be_empty
      expect(holding.(sealed).map { File.dirname(_1) }.uniq - [ "pg_notify" ]).to be_empty # which may not have been written out yet
    end
  end
end
