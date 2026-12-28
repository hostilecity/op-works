require "rails_helper"

RSpec.describe Integrations::Said do
  it "takes the credential out before it cuts, so that no half of one is left" do
    token = "a-long-credential-0123456789"
    expect(described_class.short("#{'x' * 190} #{token} was refused", token, nil, "x")).to eq("#{'x' * 190} [CREDENTI")
    expect(described_class.short("bad #{token}", "other-credential", token)).to eq("bad [CREDENTIAL2]")
    expect(described_class.short("bad \xFF #{token}", token)).to eq("bad \uFFFD [CREDENTIAL]")
    expect([ described_class.short(nil, token), described_class.short("no") ]).to eq([ nil, "no" ])
  end
end
