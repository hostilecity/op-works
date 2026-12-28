require "rails_helper"

# A form an operator types into submits outside Turbo, so a deploy between opening the page and submitting can't lose the
# answer (app/javascript/application.js). Filters (GET) keep Turbo, as do button_to's one-button forms,
# and those of _reach_sync and _runner_refresh, which are such: the button is in another form, whose typing the answer leaves alone.
RSpec.describe "Forms that are typed into" do
  it "are all outside Turbo" do
    forms = Rails.root.glob("app/views/**/*.erb").flat_map { |path| path.read.scan(/<%= form_with .*?\bdo\b/m).map { [ path.basename.to_s, _1 ] } }
    expect(forms.size).to be > 10
    expect(forms.reject { |_, form| form.include?("method: :get") || form.include?("turbo: false") }.map(&:first)).to match_array(%w[_reach_sync.html.erb _runner_refresh.html.erb])
    %w[shared/_reach_sync instances/_runner_refresh].each do |view|
      expect(Rails.root.join("app/views/#{view}.html.erb").read.scan(/\b\w+_(?:field|area|tag|select|button|box)(?:_tag)?\b/).uniq).to eq(%w[hidden_field_tag])
    end
  end
end
