require "rails_helper"
require "rake"

# bin/rails credentials:keypair (P1-INTEGRATIONS): a fresh pair for CREDENTIALS_PUBLIC_KEY and CREDENTIALS_PRIVATE_KEY.
RSpec.describe "credentials:keypair" do
  before(:all) { Rails.application.load_tasks if Rake::Task.tasks.none? { _1.name == "credentials:keypair" } }

  it "prints a pair that seals and opens" do
    task = Rake::Task["credentials:keypair"].tap(&:reenable)
    output = StringIO.new
    stdout, stderr = $stdout, $stderr
    $stdout, $stderr = output, StringIO.new
    task.invoke
    $stdout, $stderr = stdout, stderr
    pair = output.string.lines.to_h { _1.strip.split("=", 2) }
    expect(pair.keys).to eq(%w[CREDENTIALS_PUBLIC_KEY CREDENTIALS_PRIVATE_KEY])
    expect(OpenSSL::PKey.new_raw_private_key("X25519", Base64.strict_decode64(pair["CREDENTIALS_PRIVATE_KEY"])).raw_public_key)
      .to eq(Base64.strict_decode64(pair["CREDENTIALS_PUBLIC_KEY"]))
  ensure
    $stdout, $stderr = stdout, stderr if stdout
  end
end
