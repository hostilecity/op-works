require "rails_helper"

# The top bar's search with its script (FIND-ANYTHING; mockups search-*.html): it lists while typing, and works from the
# keyboard and on a phone. SEARCH_DUMPS=<folder> saves pictures.
RSpec.describe "The top bar's search", type: :system do
  let(:db) { Instance.find_by!(name: "db-1") }

  def box = find("#find_q", visible: :all)

  def focused = page.evaluate_script("document.activeElement.id || document.activeElement.querySelector('strong')?.textContent || document.activeElement.getAttribute('aria-label') || document.activeElement.tagName")

  def finding(path) = "a[href='#{path}']"

  def picture(name) = (page.save_screenshot(File.join(ENV["SEARCH_DUMPS"], "#{name}.png")) if ENV["SEARCH_DUMPS"])

  def refresh = page.execute_script(%(document.body.insertAdjacentHTML("beforeend", '<turbo-stream action="refresh"></turbo-stream>')))

  before do
    Heartbeat.beat!("worker")
    overview_tenant!("shop")
    overview_vm!("db-1", "shop", ipv4: "10.28.192.6")
    overview_vm!("db-2", "shop", ipv4: "10.28.192.7")
    sign_in_in_browser
    visit instances_path
  end

  it "lists what matches while typing, says how many, and Enter opens the first" do
    picture("closed-1400")
    box.send_keys("db-1")
    expect(page).to have_css(".find-pop h2", text: "Instances")
    expect(page).to have_css(".find-any [role=status]", text: "2 found", visible: :all)
    picture("results-1400")
    box.send_keys("0")
    expect(page).to have_css(".find-pop p", text: "Nothing found")
    picture("none-1400")
    box.send_keys(:enter)
    expect(page).to have_css(".find-pop p", text: "Nothing found")
    expect(page).to have_current_path(instances_path)
    box.send_keys(:backspace, :enter) # before the list has come back
    expect(page).to have_current_path(instance_path(db))
    expect(box.value).to eq("")
    expect(page).to have_no_css(".find-pop")
  end

  it "opens with / and Ctrl+K, but not while something else is typed in, and the arrow keys and Escape work" do
    find("body").send_keys("/")
    expect([ focused, box.value ]).to eq([ "find_q", "" ])
    box.send_keys("db")
    expect(page).to have_css(".find-pop #{finding(instance_path(db))}")
    box.send_keys(:down)
    expect(focused).to eq("db-1")
    page.driver.browser.keyboard.type(:down)
    expect(focused).to eq("db-2")
    page.driver.browser.keyboard.type(:up, :up)
    expect(focused).to eq("find_q")
    box.send_keys(:down, :escape)
    expect(page).to have_no_css(".find-pop")
    expect([ focused, box.value ]).to eq([ "find_q", "db" ])
    box.send_keys(:escape)
    expect(box.value).to eq("")

    find("#instance_filter").send_keys("a/b")
    expect([ focused, find("#instance_filter").value ]).to eq([ "instance_filter", "a/b" ])
    find("#instance_filter").send_keys([ :control, "k" ])
    expect(focused).to eq("find_q")

    find("details.bell > summary").click
    expect(page).to have_css("details.bell[open]")
    find("details.bell > summary").send_keys("/")
    expect(page).to have_no_css("details.bell[open]")
    expect(focused).to eq("find_q")
  end

  it "does nothing while a dialog is open, in it or behind it" do
    visit instance_path(db, dialog: "expose")
    expect(page).to have_css("dialog:modal")
    before = focused
    [ "/", [ :control, "k" ] ].each { |keys| page.driver.browser.keyboard.type(*keys) }
    page.evaluate_script("document.activeElement.blur()")
    [ "/", [ :control, "k" ] ].each { |keys| page.driver.browser.keyboard.type(*keys) }
    expect(focused).not_to eq("find_q")
    expect(before).not_to eq("find_q")
    expect(page).to have_css("dialog:modal")
    expect(page).to have_no_css("header.finding")
  end

  it "keeps the top bar on one row at every width" do
    [ 320, 390, 768, 800, 850, 1400 ].each do |width|
      page.driver.browser.resize(width:, height: 844)
      expect(page.evaluate_script("document.querySelector('.top-bar').getBoundingClientRect().height")).to be_between(56, 58), "at #{width}"
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= width
    end
    page.driver.browser.resize(width: 768, height: 844)
    expect(page.evaluate_script("document.querySelector('.find-any').offsetWidth")).to be > 250
    picture("closed-768")
    page.driver.browser.resize(width: 320, height: 844)
    picture("closed-320")
  end

  it "opens nothing when more is typed before a slow answer to Enter" do
    page.execute_script(<<~JS)
      const real = window.fetch
      window.fetch = (url, options = {}) => String(url).includes("q=db-1&") || String(url).endsWith("q=db-1")
        ? new Promise((_, reject) => options.signal.addEventListener("abort", () => reject(new DOMException("", "AbortError")))) : real(url, options)
    JS
    box.send_keys("db-1", :enter)
    sleep 0.3
    box.send_keys("0")
    expect(page).to have_css(".find-pop p", text: "Nothing found")
    sleep 0.5
    expect(page).to have_current_path(instances_path)
    expect(box.value).to eq("db-10")
  end

  it "closes on a click or focus elsewhere, and a live refresh leaves it open" do
    box.send_keys("db-1")
    expect(page).to have_css(".find-pop a", minimum: 2)
    overview_vm!("new-1", "shop")
    refresh
    expect(page).to have_css(".list > .tn", text: "new-1") # the page itself refreshed
    expect(page).to have_css(".find-pop a", minimum: 2)
    expect(box.value).to eq("db-1")
    page.driver.browser.mouse.click(x: 1300, y: 850)
    expect(page).to have_no_css(".find-pop")
    box.click
    expect(page).to have_css(".find-pop a", minimum: 2)
    page.execute_script("document.querySelector('main a').focus()")
    expect(page).to have_no_css(".find-pop")
  end

  it "is behind a button on a phone" do
    page.current_window.resize_to(390, 844)
    expect(page).to have_no_css(".find-any")
    picture("closed-390")
    find("a[aria-label='Search']").click
    expect(focused).to eq("find_q")
    box.send_keys("db-1")
    expect(page).to have_css(".find-pop a", minimum: 2)
    picture("results-390")
    expect(page.evaluate_script("document.documentElement.scrollWidth")).to eq(390)
    box.send_keys(:escape)
    expect(page).to have_no_css(".find-pop")
    expect(focused).to eq("find_q")
    box.send_keys(:escape)
    expect(page).to have_no_css(".find-any")
    expect(focused).to eq("Search")
    find("a[aria-label='Search']").click
    find("a[aria-label='Close search']").click
    expect(page).to have_no_css(".find-any")
    expect(focused).to eq("Search")
    find("a[aria-label='Search']").click
    box.send_keys("db-1", :enter)
    expect(page).to have_current_path(instance_path(db))
    expect(page).to have_no_css(".find-any")
  end

  it "has nothing for axe to find: closed, open with something and with nothing, and as a page" do
    found = [ 1400, 390 ].flat_map do |width|
      visit account_path # no list's rows, whose contrast can't be measured under the open box
      page.driver.browser.resize(width:, height: 900)
      closed = accessibility_problems
      find("a[aria-label='Search']").click if width == 390
      box.send_keys("db")
      expect(page).to have_css(".find-pop a", minimum: 4)
      listed = accessibility_problems
      box.send_keys("-9")
      expect(page).to have_css(".find-pop p", text: "Nothing found")
      none = accessibility_problems
      visit search_path(q: "db")
      closed + listed + none + accessibility_problems
    end
    expect(found).to eq([])
  end

  it "opens the page of what was found when the list can't be read here" do
    page.execute_script("const real = window.fetch; window.fetch = (url, ...rest) => String(url).includes('/search/found') ? Promise.reject(new TypeError('offline')) : real(url, ...rest)")
    box.send_keys("db-1", :enter)
    expect(page).to have_css("h1", text: "Search")
    expect(page).to have_css(".find-page #{finding(instance_path(db))}")
  end
end
