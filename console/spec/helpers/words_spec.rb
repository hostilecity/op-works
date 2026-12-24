require "rails_helper"

# Words that several screens share (NEW-LOOK).
RSpec.describe "Shared words", type: :helper do
  it "calls a run or a change that ended well Done, and any other by its own state" do
    expect(%w[succeeded applied failed waiting_for_approval].map { helper.ended_words(_1) }).to eq([ "Done", "Done", "Failed", "Waiting for approval" ])
  end

  it "links each integration that Docker needs, and leaves any other reason as it is" do
    links = Nokogiri::HTML.fragment(helper.docker_blocked_words("Set up Instance access and GitHub in Settings, Integrations first."))
    expect(links.text).to eq("Set up Instance access and GitHub in Settings, Integrations first.")
    expect(links.css("a").map { [ _1.text, _1["href"] ] }).to eq([ [ "Instance access", "/settings/integrations/vm_access/edit" ], [ "GitHub", "/settings/integrations/github_app/edit" ] ])
    expect(helper.docker_blocked_words("web-1 has no Docker on main.")).to eq("web-1 has no Docker on main.")
  end
end
