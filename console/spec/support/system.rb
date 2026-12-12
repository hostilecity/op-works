require "capybara/cuprite"

# Puma sets RACK_ENV to development when it is unset, and OmniAuth then raises its failures instead of redirecting them,
# in every spec run after a system spec started the server.
ENV["RACK_ENV"] ||= "test"

# System specs (TOPBAR-BELL): the console in headless Chrome, driven over the DevTools protocol by Cuprite, so no
# driver binary is needed: only Chrome or Chromium (CI installs Debian's chromium). Sandboxing is off because CI runs
# the suite as root in a container, where Chrome refuses to start with it.
Capybara.register_driver(:cuprite_console) do |app|
  Capybara::Cuprite::Driver.new(app, window_size: [ 1400, 900 ], browser_options: { "no-sandbox" => nil }, process_timeout: 30, timeout: 15)
end
Capybara.server = :puma, { Silent: true }

RSpec.configure do |config|
  config.before(:each, type: :system) { driven_by :cuprite_console }
end

# Signs in through the sign-in page's button, with OmniAuth's test mode standing in for Google.
module SystemSignIn
  def sign_in_in_browser(email: "operator@example.com")
    allow_operator(email) unless OperatorAllowlistEntry.allowed?(email)
    OmniAuth.config.mock_auth[:google_oauth2] = google_auth(email:)
    visit sign_in_path
    click_on "Sign in with Google"
    expect(page).to have_css("details.bell")
  end
end

RSpec.configure { |config| config.include SystemSignIn, type: :system }
