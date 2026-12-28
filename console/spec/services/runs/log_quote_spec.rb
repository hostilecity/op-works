require "rails_helper"

# What may be shown of a tool's line outside its log (FAILURE-WHY): the log has masked what the run was given; this is the rest.
RSpec.describe Runs::LogQuote do
  def clean(...) = described_class.clean(...)

  it "takes out what it can take out whole, and leaves the words around it" do
    { %(Get "https://cdn.example.org/a/b?X-Goog-Expires=9": EOF) => %(Get "https://cdn.example.org/…": EOF), "postgres://app:hunter2x@db-1:5432/shop refused" => "postgres://db-1:5432/… refused",
      "posting to https://hooks.slack.com/services/T0/B0/abcdefgh failed" => "posting to https://hooks.slack.com/… failed", "posting to hooks.slack.com/services/T0/B0/abcdefgh failed" => "posting to hooks.slack.com/… failed",
      %(sent {"token": "abc def", "code": 4}) => %(sent {"(…), "code": 4}), "failed: api_key=AbC123xyz" => "failed: (…)", "failed: password=ab,cd" => "failed: (…)",
      "got 9f86d081884c7d659a2feaa0c55ad015 back" => "got … back", "made q7Xk29Lm4Zt8Vw1R today" => "made … today", "dGhpcyBpcyBhIHNlY3JldCBrZXkgMTIz== is it" => "…== is it",
      "id 550e8400-e29b-41d4-a716-446655440000 gone" => "id … gone", "made QwErTyUiOpAsDfGhJkLz" => "made …" }.each { |line, shown| expect(clean(line)).to eq(shown), "#{line} => #{clean(line)}" }
  end

  it "shows nothing when it speaks of a secret whose value can't be told from the words around it" do
    [ "-----BEGIN PRIVATE KEY----- MIIE", "the password 'hunter2x' is too weak", "password is hunter2x", "PASSPHRASE hunter2x", "mysql -u root -phunter2x failed", "password=ab,cd refused", "password=ab cd", "app:hunter2x@localhost refused",
      "https://app:hun/ter2x@db-1/shop refused", "remote: ghp_abcdefghijklmnopqrstuvwxyzabcdefghij", "sent sig=abc123 to it", "session abcdef expired", "the signature abcdef is wrong", "pw hunter2x", "pass: hunter2x and", "login --password hunter2x --user app",
      "Authorization: Bearer abc.def", "X-Api-Key: abc and more", %(password: "ab\\"cd" x), "DB_PASSWORD hunter2x", "dbPassword hunter2x", "a key: abc def", "cookie=abc; path=/ was sent", "xoxb-abc-def was refused", "cloning jane:hunter2x@git.example.org" ].each { |line| expect(clean(line)).to be_nil, "#{line} => #{clean(line)}" }
  end

  it "leaves an ordinary error as it is" do
    [ "Destination directory /opt/postgres does not exist", "failed to register layer: write /usr/lib/postgresql/17/bin/postgres: no space left on device", "Failed to create DNS record: An identical record already exists. (81058)",
      "Cannot complete login due to an incorrect user name or password.", "Could not connect to download.docker.com:443 (192.0.2.7), connection timed out", "Invalid API Token",
      "The name 'web-3' already exists.", "error in module.web-3.cloudflare_record.this[0]", "E: Could not get lock /var/lib/dpkg/lock-frontend. It is held by process 812 (unattended-upgr)", "Host key verification failed",
      "debian13-2026-w50.ova isn't there", "[DB_PASSWORD] was refused" ].each { |line| expect(clean(line)).to eq(line) }
  end

  it "is one line, without colours, cut at a word, from where it says what is asked for" do
    expect(clean("\e[31mError:\e[0m\n one\ttwo\u0007")).to eq("Error: one two")
    long = "#{'before ' * 60}could not connect to a.example.org #{'after ' * 60}"
    expect(clean(long)).to start_with("before").and end_with("…")
    expect(clean(long, from: /could not connect/)).to start_with("could not connect to a.example.org after").and(satisfy { _1.length <= 300 })
    expect(clean("#{'before ' * 60}password=could not connect to it", from: /could not connect/)).to be_nil
    expect([ clean(""), clean(nil), clean("\e[0m") ]).to eq([ nil, nil, nil ])
  end

  it "is quick on any line the log can hold, and nothing on an error" do
    [ "a" * 3_900, "a-" * 1_950, "password" * 480, "key=" * 970, "a.b" * 1_300, "https://" * 480, '"' * 3_900, "x:" * 1_950, "token=\"" * 480, "ab1" * 1_300, "=" * 3_900, " " * 3_900, "\e[" * 1_900, "[a_" * 1_300, "é" * 3_900 ].each do |line|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      [ clean(line), clean("#{line} could not connect to it #{line}", from: /could not connect/) ]
      took = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      expect(took).to be < 0.3, "#{line.first(12)}: #{took}"
    end
    allow(described_class).to receive(:safe).and_raise(Regexp::TimeoutError)
    expect(clean("x")).to be_nil
  end

  it "takes a task's name as its role wrote it" do
    expect(described_class.name(" Write password file ")).to eq("Write password file")
    [ "", "x " * 60, "Log in with q7Xk29Lm4Zt8Vw1R", "ghp_abc" ].each { |name| expect(described_class.name(name)).to be_nil }
  end
end
