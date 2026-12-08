require "rails_helper"

# A form an operator types into submits outside Turbo, so a deploy between opening the page and submitting can't lose the
# answer (app/javascript/application.js). Filters (GET) keep Turbo, as do button_to's one-button forms.
RSpec.describe "Forms that are typed into" do
  it "are all outside Turbo" do
    forms = Rails.root.glob("app/views/**/*.erb").flat_map { |path| path.read.scan(/<%= form_with .*?\bdo\b/m).map { [ path.basename.to_s, _1 ] } }
    expect(forms.size).to be > 10
    expect(forms.reject { |_, form| form.include?("method: :get") || form.include?("turbo: false") }).to be_empty
  end
end
