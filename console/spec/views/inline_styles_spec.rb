require "rails_helper"

# The CSP allows no inline style attributes (config/initializers/content_security_policy.rb), so the browser drops them:
# Overview's capacity bars drew full width whatever they held. Sizes and widths go in classes or SVG attributes.
RSpec.describe "Inline styles in the views" do
  it "uses no style attributes, which the CSP would drop" do
    offenders = Rails.root.glob("app/{views,helpers,components}/**/*.{erb,rb}").select { _1.read.match?(/\sstyle=["']|\bstyle:\s/) }
    expect(offenders.map { _1.relative_path_from(Rails.root).to_s }).to be_empty
  end
end
