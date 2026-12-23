require "rails_helper"

# The console never looks a name up in DNS itself: a resolver asked for a new name before its record is made may remember
# "no such name" for up to half an hour. The worker asks Cloudflare's API instead (Runs::CloudflareRecords).
RSpec.describe "DNS lookups" do
  it "are nowhere in the console's code" do
    asking = Rails.root.glob("{app,lib,config}/**/*.{rb,rake}").select { _1.read.match?(/\bResolv\b|\bgetaddrinfo\b|\bgetaddress\b|\bAddrinfo\b|gethostbyname/) }
    expect(asking.map { _1.relative_path_from(Rails.root).to_s }).to eq([])
  end
end
