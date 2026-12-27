require "rails_helper"

# The hostname's domain list in the browser (HOSTNAME-FIELD): opened in place, searched, and chosen by hand and by keyboard.
RSpec.describe "Request instance's hostname", type: :system do
  before do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ label: "debian13", ovf_path: "/rails/storage/images/debian13.ova" })
    HostCapacity.create!(vcpus: 16, memory_gb: 64, disk_gb: 1000, set_by_label: "owner@example.com")
    InstanceType.create!(name: "S", vcpus: 1, memory_gb: 2, disk_gb: 40)
    new_tenant!("shop", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", interface_identifier: "opt9", root_written: true)
    sign_in_in_browser
  end

  def domains!(count, used: [])
    cloudflare_checked!(*(1..count).map { format("d%03d.example", _1) })
    used.each_with_index { |domain, i| Instance.create!(tenant: "shop", name: "vm#{i}", address: "module.vm#{i}", in_git: true, in_state: true, dns_name: "vm#{i}.#{domain}") }
    visit new_vm_request_path(tenant: "shop")
    choose "Debian 13"
  end

  def row = find_by_id("vm_request_domain")

  def sent = page.evaluate_script("new FormData(document.querySelector('.hn').closest('form')).get('vm_request[dns_zone]')")

  def focused = page.evaluate_script("document.activeElement.id || document.activeElement.getAttribute('role')")

  def active = page.evaluate_script("document.getElementById(document.activeElement.getAttribute('aria-activedescendant'))?.dataset.value")

  def shown = all("#vm_request_domains [role=option]").map(&:text)

  def press(*keys) = keys.each { page.driver.browser.keyboard.type(_1) }

  it "opens in the box, searches every domain, and gives the focus back once one is chosen" do
    domains!(12, used: %w[d007.example])
    expect(page).to have_no_css("#vm_request_dns_zone")
    expect(row).to have_text("Choose a domain")
    expect(page).to have_no_text("The domain can’t be changed later")

    row.click
    expect(row["aria-expanded"]).to eq("true")
    expect(page).to have_text("The domain can’t be changed later")
    expect(focused).to eq("combobox")
    expect(shown).to eq(%w[d007.example d001.example d002.example d003.example d004.example])
    click_on "Show 7 more"
    expect(shown.size).to eq(12)
    expect(active).to eq("d005.example") # the first of those it brought

    press("d01")
    expect(shown).to eq(%w[d010.example d011.example d012.example])
    expect(all(".hn-option mark").map(&:text)).to eq(%w[d01 d01 d01])
    expect(page).to have_no_css(".hn-head", text: "Used here")
    press("x")
    expect(page).to have_css("[role=status]", text: "No domain matches")
    press(:backspace, :down, :enter)
    expect(row).to have_text(".d011.example")
    expect([ row["aria-expanded"], focused, sent ]).to eq([ "false", "vm_request_domain", "d011.example" ])
    expect(page).to have_text("The domain can’t be changed later")

    row.click # the one chosen shows, though it is behind Show more
    expect(page).to have_css("[role=option][aria-selected=true]", text: "d011.example", count: 1)
    press(:escape)
    expect([ row["aria-expanded"], focused ]).to eq(%w[false vm_request_domain])
    row.click
    find("[role=option]", text: "d001.example").click
    expect(sent).to eq("d001.example")
    row.click
    fill_in "Hostname", with: "web-1" # the list closes when the focus leaves it, and takes nothing back
    expect(page).to have_no_css("#vm_request_domains")
    expect(focused).to eq("vm_request_name")
  end

  it "needs no search with a few, and the keyboard is enough" do
    domains!(3)
    row.send_keys(:enter)
    expect(page).to have_no_css("#vm_request_domains input")
    expect(focused).to eq("vm_request_domain_options")
    expect(active).to eq("d001.example") # shown at once
    expect(page).to have_css(".hn-option.on", count: 1, text: "d001.example")
    press(:up)
    expect(active).to eq("d003.example")
    press(:home, :down, :end, :up, :space)
    expect(sent).to eq("d002.example")
    row.send_keys(:enter)
    expect(active).to eq("d002.example")
    press("d")
    expect(active).to eq("d001.example")
    press("q", :enter)
    expect(sent).to eq("d001.example")
  end

  it "goes to the row when no domain was chosen, and stays short with a hundred" do
    domains!(100)
    fill_in "Hostname", with: "web-1"
    choose "S1 vCPU"
    find_by_id("continue").click
    expect(page).to have_css("#vm_request_dns_zone_error", text: "Choose a domain")
    expect(focused).to eq("vm_request_domain")
    row.click
    expect(shown.size).to eq(4)
    click_on "Show 96 more"
    expect(page.evaluate_script("document.getElementById('vm_request_domains').offsetHeight")).to be < 400
  end

  it "is a select in the same box without JavaScript, and one domain needs none" do
    page.driver.browser.page.command("Emulation.setScriptExecutionDisabled", value: true)
    domains!(12)
    expect(page).to have_no_css("button#vm_request_domain")
    choose "Debian 13"
    find_by_id("continue").click # which opens the rest
    select ".d002.example", from: "vm_request_dns_zone"
    fill_in "Hostname", with: "web-1"
    find_by_id("continue").click
    expect(page).to have_select("vm_request_dns_zone", selected: ".d002.example")
    domains!(1)
    expect(page).to have_css(".hn-box div.hn-row", text: ".d001.example")
  end
end
