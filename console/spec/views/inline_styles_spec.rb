require "rails_helper"

# The CSP allows no inline style attributes (config/initializers/content_security_policy.rb), so the browser drops them:
# Overview's capacity bars drew full width whatever they held. Sizes and widths go in classes or SVG attributes.
# Mailer views are left out: email isn't under the CSP.
RSpec.describe "Inline styles in the views" do
  let(:style) { /(?<![\w-])style\s*=(?!>)|(?<![\w-])style:|[:"']style["']?\s*=>/ }

  it "recognises a style attribute however it is written, and nothing else" do
    [ '<div style="width: 9%">', "<div style=<%= x %>>", 'tag.div(style:"x")', 'tag.div(style: "x")', '{ "style" => "x" }', '{ :style => "x" }' ]
      .each { expect(_1).to match(style) }
    [ 'data: { "data-style": 1 }', '<div data-style="x">', "stylesheet_link_tag", "# the house style is" ].each { expect(_1).not_to match(style) }
  end

  it "uses no style attributes, which the CSP would drop" do
    files = Rails.root.glob("app/{views,helpers,components}/**/*.{erb,rb}").reject { _1.to_s.include?("mailer") }
    offenders = files.select { _1.read.match?(style) }
    expect(offenders.map { _1.relative_path_from(Rails.root).to_s }).to be_empty
  end
end
