require "rails_helper"

# A password the console makes, in the browser (MADE-PASSWORD, AC-4.3): the choice, the code, the one look, and that no reload,
# Back or Escape shows it again or loses it unasked.
RSpec.describe "A password that is shown once", type: :system do
  let(:operator) { Operator.find_by!(email: "operator@example.com") }
  let(:db) { Instance.find_by!(name: "db-1") }

  around { |example| Capybara.using_wait_time(15) { example.run } }

  before do
    sample_network!
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.where(name: "db-1").delete_all
    sign_in_in_browser
    @secret = enrol_second_factor(operator).first
  end

  def install
    visit instance_path(db, tab: "services", install: "postgres")
    fill_in "Application user (required)", with: "shop"
    fill_in "Databases (required)", with: "shop_production"
    choose "None"
    find("#service_dialog button[type=submit]").click
  end

  def reload = page.driver.refresh

  it "is made after a code, copied, and gone after Done, a reload and Back" do
    ServiceSecret.put!(name: "SHOP_DB", value: "one that is saved", actor: operator)
    visit instance_path(db, tab: "services", install: "postgres")
    expect(page).to have_no_field("Secret")
    choose "Use a saved secret"
    expect(page).to have_select("Secret", options: [ "Choose one", "SHOP_DB" ])
    install
    expect(page).to have_css("#second_factor_dialog[open] h2", text: "Enter your code to make a password for PostgreSQL")
    find("#second_factor_dialog").fill_in "Authenticator code", with: totp_code(@secret)

    expect(page).to have_css("dialog#made_password:modal")
    change = ChangeRequest.last
    password = find_by_id("made_password_value").text
    expect(ServiceSecret.find_by!(name: "SHOP_DB_PASSWORD").value).to eq(password)
    expect(page).to have_current_path(change_request_path(change))
    [ 1400, 390 ].each do |width|
      page.driver.browser.resize(width:, height: 900)
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= width
      expect(accessibility_problems).to eq([])
    end
    3.times { page.driver.browser.keyboard.type(:Escape) }
    expect(page).to have_css("dialog#made_password:modal")
    expect(find_by_id("made_password_value").text).to eq(password)

    click_on "Done"
    expect(page).to have_no_css("#made_password")
    expect(page).to have_current_path(change_request_path(change))
    page.go_back # past it: Done took its place
    expect(page).to have_no_css("h1", text: "Install PostgreSQL on db-1")
    expect(page.html).not_to include(password)
    page.go_forward
    expect(page).to have_css("h1", text: "Install PostgreSQL on db-1")
    expect(page.html).not_to include(password)
  end

  it "is gone after a reload, which posts nothing" do
    operator.operator_sessions.update_all(second_factor_valid_until: 1.hour.from_now)
    install
    expect(page).to have_css("dialog#made_password:modal")
    password = find_by_id("made_password_value").text
    reload
    expect(page).to have_no_css("#made_password")
    expect(page).to have_css("h1", text: "Install PostgreSQL on db-1")
    expect(page.html).not_to include(password)
    expect(ServiceSecret.count).to eq(1)
  end
end
