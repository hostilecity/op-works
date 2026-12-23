require "rails_helper"

RSpec.describe LogRedaction do
  def line(text) = described_class.lines([ text ]).first

  it "hides what follows a secret's name, however it is written" do
    { 'Parameters: {"token"=>"abc", "id"=>"8812"}' => 'Parameters: {"token"=>"[hidden]", "id"=>"8812"}',
      '{"user":"jane","password":"a b\"c","n":1}' => '{"user":"jane","password":"[hidden]","n":1}',
      '{\"api_key\":\"xyz\",\"n\":1}' => '{\"api_key\":\"[hidden]\",\"n\":1}',
      "password=hunter2&next=/home" => "password=[hidden]&next=/home", "client_secret: s3 rest" => "client_secret: [hidden] rest", "DB_PASSWORD = x" => "DB_PASSWORD = [hidden]",
      'password="never closed and more' => 'password="[hidden]', "GET /reset?reset_token=abc HTTP/1.1" => "GET /reset?reset_token=[hidden] HTTP/1.1" }.each { |from, to| expect(line(from)).to eq(to) }
  end

  it "hides credentials in headers, addresses and web tokens" do
    { "Authorization: Bearer abc.def" => "Authorization: Bearer [hidden]", "authorization: Basic dXNlcjpwYXNz" => "authorization: Basic [hidden]", "sent Bearer abcdef123" => "sent Bearer [hidden]",
      "Cookie: a=1; _session=xyz; b=2" => "Cookie: [hidden]", "Set-Cookie: sid=1; HttpOnly" => "Set-Cookie: [hidden]", '"Cookie"=>"a=1; b=2", "x"=>1' => '"Cookie"=>"[hidden]", "x"=>1',
      "to postgres://shop:pw@db.example.net/shop" => "to postgres://[hidden]@db.example.net/shop", "got eyJhbGciOiJI.eyJzdWIi.c2ln now" => "got [hidden] now",
      "key #{'aB3' * 12}" => "key [hidden]" }.each { |from, to| expect(line(from)).to eq(to) }
  end

  it "hides every line of a private key, also one that began before the first line" do
    key = [ "-----BEGIN RSA PRIVATE KEY-----", "abc", "def=", "-----END RSA PRIVATE KEY-----" ]
    expect(described_class.lines([ "a", *key, "b" ])).to eq([ "a", *([ "[hidden]" ] * 4), "b" ])
    expect(described_class.lines([ *key.drop(1), "b" ])).to eq([ *([ "[hidden]" ] * 3), "b" ])
  end

  it "leaves the rest as it is" do
    [ 'Started GET "/up" for 172.30.5.2', "Completed 200 OK in 2ms", "Enqueued SendOrderJob (Job ID: 5f2c0e1b-1111-4111-8111-5f2c0e1b0000)", "mail to jane@example.com", "https://app.example.net/a@b", "" ].each { expect(line(_1)).to eq(_1) }
  end

  it "takes a hostile line in good time" do
    [ "password=\"#{'\\"' * 4000}", "token" * 1600, "cookie: #{'"' * 8000}", "://#{'a:' * 4000}" ].each do |text|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      line(text)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
    end
  end
end
