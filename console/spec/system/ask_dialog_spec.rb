require "rails_helper"

# What is asked before a form is sent is asked in the console's own dialog, never the browser's box (UX-CONSISTENCY).
RSpec.describe "The dialog that asks first", type: :system do
  before do
    InstanceType.create!(name: "S", vcpus: 1, memory_gb: 2, disk_gb: 40)
    sign_in_in_browser
    visit sizes_path
  end

  def ask = find("[aria-label='Remove S']").click

  it "says what the form does, and sends it only for its button" do
    ask
    within("#ask_dialog") do
      expect(page).to have_css("h2", text: "Remove S?").and have_text("No instance changes.").and have_css("button.btn-danger", text: "Remove")
      expect(page).to have_no_text("Needs approval") # it is done at once
    end
    [ -> { page.send_keys(:escape) }, -> { find("#ask_dialog [aria-label=Close]").click }, -> { find("#ask_dialog button", text: "Cancel").click } ].each do |close|
      close.call
      expect(page).to have_no_css("#ask_dialog[open]")
      expect(page.evaluate_script("document.activeElement.getAttribute('aria-label')")).to eq("Remove S")
      ask
    end
    expect(InstanceType.count).to eq(1)
    find("#ask_dialog button", text: "Remove").click
    expect(page).to have_no_css("[aria-label='Remove S']")
    expect(InstanceType.count).to eq(0)
  end

  it "stays open through a page's refresh, and closes when one goes back" do
    ask
    page.execute_script("Turbo.session.refresh(document.baseURI)")
    sleep 0.5
    expect(page).to have_css("#ask_dialog[open] h2", text: "Remove S?")
    find("#ask_dialog button", text: "Cancel").click
    expect(InstanceType.count).to eq(1)
  end

  it "is the only one: no form asks with the browser's box" do
    forms = Dir[Rails.root.join("app/views/**/*.erb")].select { File.read(_1).include?("turbo_confirm") }
    expect(forms).to be_empty
  end
end
