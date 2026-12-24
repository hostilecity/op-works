require "rails_helper"

# Your account and what is behind it (NEW-LOOK), and the sign-in page, at every width.
RSpec.describe "Your account", type: :system do
  it "fits at every width: setting up, the account, new codes and the codes themselves" do
    sign_in_in_browser(email: "someone-with-a-rather-long-address@mail.example.com")
    visit account_path
    expect(page).to have_css("h1", text: "Your account").and have_button("Sign out", minimum: 1)
    expect_to_fit
    visit setup_second_factor_path
    expect(page).to have_css("#totp_key")
    expect_to_fit
    secret = enrol_second_factor(Operator.last).first
    [ account_path, setup_second_factor_path, new_recovery_codes_path ].each do |path|
      visit path
      expect_to_fit
    end
    click_on "Make new codes"
    find("#second_factor_dialog input", match: :first).set(totp_code(secret))
    expect(page).to have_css("#recovery_codes li", count: 10)
    expect_to_fit
  end
end
