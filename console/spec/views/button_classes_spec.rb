require "rails_helper"

# A btn-* class the stylesheet doesn't define renders as bare text (Build now on Images, #186): every one the views use
# must exist in application.css.
RSpec.describe "Button classes in the views" do
  it "uses only btn classes that application.css defines" do
    css = Rails.root.join("app/assets/tailwind/application.css").read
    defined = css.scan(/\.(btn[a-z-]*)\b/).flatten.uniq
    used = Rails.root.glob("app/{views,helpers}/**/*.{erb,rb}").flat_map { _1.read.scan(/\bbtn[a-z-]*\b/) }.uniq
    expect(used - defined).to be_empty
  end
end
