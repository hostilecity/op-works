require "rails_helper"

# What visitors can be sent in the page's place (MAINTENANCE-JSON). What the tunnel's instance takes is the same, by
# ansible/tests/test_tunnel_maintenance.py.
RSpec.describe MaintenanceAnswer do
  def problems(code: "503", body: "{}") = described_class.new(code:, body:).then { _1.valid? ? {} : _1.errors.to_hash.transform_values(&:first) }

  it "takes 200 and 400 to 599, but for those Cloudflare would replace" do
    [ 200, 400, 418, 501, 503, 505, 519, 531, 599, " 503 " ].each { |code| expect(problems(code:)).to eq({}), code.to_s }
    [ "", "abc", "50", "5030", "503.0", "-503", 100, 201, 204, 301, 302, 304, 399, 600, "٥٠٣" ].each { |code| expect(problems(code:)).to eq({ code: "Use 200, or a code from 400 to 599" }), code.to_s }
    [ 502, 504, 520, 525, 530 ].each { |code| expect(problems(code:)).to eq({ code: "Cloudflare would replace this code: use 503" }), code.to_s }
  end

  it "takes any JSON up to 4 KB, and says at which line it stops being JSON" do
    [ "null", "0", '"ü"', "[]", %({"a": "{{ b }} </script>"}\n), %({"a": 1, "a": 2}), %("#{'x' * 4094}") ].each { |body| expect(problems(body:)).to eq({}), body.first(30) }
    { "" => "Enter the JSON", " \n" => "Enter the JSON", %("#{'x' * 4095}") => "Use at most 4 KB", %("#{'ü' * 2048}") => "Use at most 4 KB", "#{'[' * 102}#{']' * 102}" => "This is nested too deep",
      "{" => "This isn't valid JSON: see line 1", %({\r\n"a": 1\r\n"b": 2}) => "This isn't valid JSON: see line 3", "NaN" => "This isn't valid JSON: see line 1", "[1,]" => "This isn't valid JSON: see line 1",
      "// a\n1" => "This isn't valid JSON: see line 1" }.each { |body, words| expect(problems(body:)).to eq({ body: words }), body.first(30) }
  end

  it "keeps what was typed, with a line's end as one character, and stands for it as the tunnel's instance says" do
    expect(described_class.new(code: "503", body: "{\r\n  \"a\": 1\r\n}\r\n").to_h).to eq("code" => 503, "body" => "{\n  \"a\": 1\n}\n")
    expect(described_class.new(code: 503, body: %({"a": "ü"})).digest).to eq("ddfd8e8e5b6022398648fccaf0c96ab658689cb3a4eedf2e66d05ee547e76d2b")
    expect(described_class.load(nil)).to be_nil
    expect(described_class.load(described_class::FIRST)).to be_valid
  end
end
