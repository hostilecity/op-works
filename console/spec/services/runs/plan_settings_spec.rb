require "rails_helper"

# The providers' settings a change's summary goes by (CHANGE-PAGE): read from their source at the versions the roots lock.
RSpec.describe Runs::PlanSettings do
  it "was last checked against the provider versions every root locks: read their new source before moving one here" do
    files = Rails.root.join("../tf-config").glob("**/.terraform.lock.hcl").reject { _1.to_s.include?("/.terraform/") }
    locked = files.flat_map { |file| file.read.scan(/provider "registry\.terraform\.io\/([^"]+)" \{\s+version\s+= "([^"]+)"/) }.uniq
    # hashicorp/random isn't checked: a tunnel's own change locks it, in any 3.x, and random_bytes has the one setting.
    locked.select! { |provider, _| described_class::VERSIONS.key?(provider) }
    expect(locked).to match_array(described_class::VERSIONS.to_a)
  end
end
