require "rails_helper"

# A form an operator types into submits outside Turbo, so a deploy between opening the page and submitting can't lose the
# answer (app/javascript/application.js). Filters (GET) keep Turbo, as do button_to's one-button forms,
# and _reach_sync's, which is one: its button is in another form, whose typing its answer leaves alone.
RSpec.describe "Forms that are typed into" do
  it "are all outside Turbo" do
    forms = Rails.root.glob("app/views/**/*.erb").flat_map { |path| path.read.scan(/<%= form_with .*?\bdo\b/m).map { [ path.basename.to_s, _1 ] } }
    expect(forms.size).to be > 10
    expect(forms.reject { |_, form| form.include?("method: :get") || form.include?("turbo: false") }.map(&:first)).to eq(%w[_reach_sync.html.erb])
    expect(Rails.root.join("app/views/shared/_reach_sync.html.erb").read.scan(/\b\w+_(?:field|area|tag|select|button|box)(?:_tag)?\b/).uniq).to eq(%w[hidden_field_tag])
  end
end
