require "rails_helper"

# The Overview in the browser (OVERVIEW-V2): what its stylesheet alone decides.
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

  def own_lines = page.evaluate_script("[...document.querySelectorAll('.stage .own')].filter((g) => getComputedStyle(g).visibility === 'visible').flatMap((g) => [...g.children]).length")

  it "is white, as every screen is, and so is Tenants" do
    { root_path => ".ov", tenants_path => ".tl" }.each do |path, css|
      visit path
      expect(page.evaluate_script("[document.body, document.querySelector('#{css}')].map((e) => getComputedStyle(e).backgroundColor)").uniq).to eq([ "rgb(255, 255, 255)" ])
    end
  end

  it "marks a tenant's lines while it is pointed at or has the focus" do
    visit root_path
    expect(page).to have_css(".stage .nd", count: 7).and have_no_css(".cards")
    expect(own_lines).to eq(0)
    find(".stage .nd", text: "ledger-1").hover
    expect(own_lines).to eq(2)
    find("h1").hover
    page.execute_script("[...document.querySelectorAll('.stage .nd')].find((card) => card.textContent.startsWith('build')).focus()")
    expect(own_lines).to eq(2)
    expect(page.evaluate_script("document.documentElement.scrollWidth <= innerWidth")).to be(true)
  end

  # From the review of the Tenants list, which was cut off beside the menu.
  it "fits beside the menu at every width, drawn from 1200 px up" do
    { 800 => false, 1000 => false, 1200 => true, 1280 => true, 1366 => true, 1920 => true }.each do |width, drawn|
      page.current_window.resize_to(width, 900)
      visit root_path
      expect(page).to have_css(drawn ? ".stage" : ".cards"), width.to_s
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

  it "has four things and the network as cards on a phone, with nothing wider than it" do
    page.current_window.resize_to(390, 900)
    visit root_path
    expect(page).to have_css("#needs_you li", count: 4).and have_css(".more", text: "Show 2 more", count: 1)
    expect(page).to have_no_css(".stage").and have_css(".cards .nd", count: 7)
    expect(page).to have_css(".cards .co", text: "Reaches payments on 5432. Reached by identity on 443")
    expect(page.evaluate_script("document.documentElement.scrollWidth <= innerWidth")).to be(true)
    click_on "Show 2 more"
    expect(page).to have_css("#needs_you li", count: 6).and have_no_css(".more")
  ensure
    page.current_window.resize_to(1400, 900)
  end
end
