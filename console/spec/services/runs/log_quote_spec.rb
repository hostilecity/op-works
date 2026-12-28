require "rails_helper"

# What may be shown of a tool's line outside its log (FAILURE-WHY): the log has masked what the run was given; this is the rest.
RSpec.describe Runs::LogQuote do
  def clean(...) = described_class.clean(...)

  it "takes out what looks like a secret, and leaves the words around it" do
    { %(Get "https://cdn.example.org/a/b?X-Goog-Signature=0a1b2c&Expires=9": EOF) => %(Get "https://cdn.example.org/a/b…": EOF), "postgres://app:hunter2@db-1:5432/shop refused" => "postgres://db-1:5432/shop refused",
      "Error: api_key=AbC123xyz is unknown" => "Error: api_key=… is unknown", %({"token": "abc def", "code": 4}) => %({"token": …, "code": 4}), "login --password hunter2 --user app" => "login --password … --user app",
      "X-Api-Key: abc and more" => "X-Api-Key: …", "sent Bearer eyJhbGciOi.J9 twice" => "sent Bearer … twice", "key AbCdEf0123456789AbCdEf0123456789 is bad" => "key … is bad",
      "got 9f86d081884c7d659a2feaa0c55ad015 back" => "got … back", "made q7Xk29Lm4Zt8Vw1R today" => "made … today", "dGhpcyBpcyBhIHNlY3JldCBrZXkgMTIz== is it" => "…== is it",
      "id 550e8400-e29b-41d4-a716-446655440000 gone" => "id … gone", "made QwErTyUiOpAsDfGhJkLz" => "made …" }.each { |line, shown| expect(clean(line)).to eq(shown), "#{line} => #{clean(line)}" }
  end

  it "shows nothing where it can't tell" do
    [ "-----BEGIN PRIVATE KEY----- MIIE", "the password 'hunter2' is too weak", %(its secret is "abc"), "cloning jane:hunter2@git.example.org" ].each { |line| expect(clean(line)).to be_nil, line }
  end

  it "leaves an ordinary error as it is" do
    [ "Destination directory /opt/postgres does not exist", "failed to register layer: write /usr/lib/postgresql/17/bin/postgres: no space left on device", "Failed to create DNS record: An identical record already exists. (81058)",
      "Cannot complete login due to an incorrect user name or password.", "Could not connect to download.docker.com:443 (192.0.2.7), connection timed out", "Invalid API Token", "Authentication error (10000)",
      "The name 'web-3' already exists.", "error in module.web-3.cloudflare_record.this[0]", "E: Could not get lock /var/lib/dpkg/lock-frontend. It is held by process 812 (unattended-upgr)",
      "debian13-2026-w50.ova isn't there", "[DB_PASSWORD] was refused" ].each { |line| expect(clean(line)).to eq(line) }
  end

  it "is one line, without colours, cut at a word, from where it says what is asked for" do
    expect(clean("\e[31mError:\e[0m\n one\ttwo\u0007")).to eq("Error: one two")
    long = "#{'before ' * 60}could not connect to a.example.org #{'after ' * 60}"
    expect(clean(long)).to start_with("before").and end_with("…")
    expect(clean(long, from: /could not connect/)).to start_with("could not connect to a.example.org after").and(satisfy { _1.length <= 300 })
    expect([ clean(""), clean(nil), clean("\e[0m") ]).to eq([ nil, nil, nil ])
  end
end
