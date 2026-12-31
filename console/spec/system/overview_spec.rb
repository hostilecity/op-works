require "rails_helper"

# The Overview in the browser (OVERVIEW-V2, OVERVIEW-STRIP): what its stylesheet and a live refresh decide.
RSpec.describe "Overview", type: :system do
  before do
    Heartbeat.beat!("worker")
    sample_network!
    Instance.where(name: %w[web-1 stats-1]).update_all(drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ])
    { "lb" => "off", "proxy-1" => "suspended", "auth-1" => nil }.each { |name, power_state| Instance.find_by!(name:).update!(power_state:) }
    Instance.find_by!(name: "queue-1").update!(in_state: false)
    InstanceService.find_by!(name: "auth-db").update!(state: "edited")
    sign_in_in_browser
  end

  it "is white, as every screen is, and so is Tenants" do
    { root_path => ".ov", tenants_path => ".tl" }.each do |path, css|
      visit path
      expect(page.evaluate_script("[document.body, document.querySelector('#{css}')].map((e) => getComputedStyle(e).backgroundColor)").uniq).to eq([ "rgb(255, 255, 255)" ])
    end
  end

  # From the review of the Tenants list, which was cut off beside the menu.
  it "fits beside the menu at every width" do
    [ 320, 390, 760, 761, 800, 1000, 1200, 1280, 1366, 1920 ].each do |width|
      page.current_window.resize_to(width, 900)
      visit root_path
      find("#needs_you summary").click
      expect(page).to have_css("#capacity_heading"), width.to_s
      cut = page.evaluate_script(<<~JS)
        (() => {
          const edge = document.querySelector(".ov").getBoundingClientRect().right
          const out = [...document.querySelectorAll(".ov *")].filter((e) => !e.closest(".sr-only") && e.getBoundingClientRect().width && e.getBoundingClientRect().right > edge + 1)
          return [...out.map((e) => `${e.tagName} ${e.getAttribute("class")}: ${e.textContent.slice(0, 40)}`), ...(document.documentElement.scrollWidth > innerWidth ? ["the page"] : [])]
        })()
      JS
      expect(cut).to eq([]), "cut off at #{width}: #{cut}"
    end
  ensure
    page.current_window.resize_to(1400, 900)
  end

  it "opens what else needs him, with nothing over the first, and a live refresh leaves it open" do
    [ 390, 761, 1400 ].each do |width|
      page.current_window.resize_to(width, 900)
      visit root_path
      expect(page).to have_css("#needs_you .bar a", count: 1).and have_no_css("#needs_you .row")
      apart = page.evaluate_script(<<~JS)
        (() => {
          const [said, more] = [".say", "summary"].map((css) => document.querySelector(`#needs_you ${css}`).getBoundingClientRect())
          return said.right <= more.left || said.bottom <= more.top
        })()
      JS
      expect(apart).to be(true), "the words run into the button at #{width}"
      find("#needs_you summary", text: "5 more need you").click
      expect(page).to have_css("#needs_you .row", count: 5)
    end
    Instance.find_by!(name: "queue-1").update!(in_state: true)
    page.execute_script("Turbo.session.refresh(location.href)")
    expect(page).to have_css("#needs_you summary", text: "4 more need you").and have_css("#needs_you .row", count: 4)
  ensure
    page.current_window.resize_to(1400, 900)
  end
end
