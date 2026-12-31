require "rails_helper"

# The Instances list in the browser (NEW-LOOK; mockup instances-v3.html): it fits at every width, and a row's menu opens
# over the rows below it, by hand and by keyboard.
RSpec.describe "Instances list", type: :system do
  before do
    { "shop" => 2801, "a-long-name-of-24-letters" => 2802 }.each_with_index { |(name, vlan_id), i| new_tenant!(name.first(24), posture: "public", vlan_id:, subnet: "10.28.192.#{i * 16}/28", root_written: true, interface_identifier: "opt#{i + 1}") }
    { "web-1" => {}, "an-instance-with-a-name-as-long-as-one-may-be" => { drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ], num_cpus: 16, memory_mb: 131_072, disk_gb: 1200 }, "off-1" => { power_state: "off" } }.each do |name, more|
      Instance.create!(tenant: name == "web-1" ? "shop" : "a-long-name-of-24-letter", name: name.first(40), address: "module.#{name}", in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40, ipv4: "10.128.192.114", family: "debian13", observed_at: 1.hour.ago, **more)
    end
    sign_in_in_browser
    visit instances_path
  end

  it "fits from 320 to 2000 px, its status in every row" do
    expect_to_fit
    shown = [ 1400, 1300, 1160, 960 ].index_with do |width|
      page.driver.browser.resize(width:, height: 900)
      page.evaluate_script("[...document.querySelectorAll('.tl .cols span')].filter((each) => each.getClientRects().length && !each.matches('.cols a span')).map((each) => each.textContent.split(' ')[0])")
    end
    expect(shown).to eq(1400 => %w[Instance Size Address System Status], 1300 => %w[Instance Size Address Status], 1160 => %w[Instance Address Status], 960 => [])
  end

  it "has each row's menu button on top of the link that covers the row, on a phone too, where a person presses it" do
    found = [ 1400, 1000, 390, 320 ].index_with do |width|
      page.driver.browser.resize(width:, height: 900)
      page.evaluate_script("[...document.querySelectorAll('.mr summary')].map((each) => { each.scrollIntoView({ block: 'center' }); const at = each.getBoundingClientRect(); return each.contains(document.elementFromPoint(at.left + at.width / 2, at.top + at.height / 2)) && at.width >= 24 && at.height >= 24 })")
    end
    expect(found.values.flatten).to eq([ true ] * 12)
    page.driver.browser.resize(width: 1400, height: 900)
  end

  # What is under the middle of a part: the row's own link, or its status's.
  UNDER = <<~JS.freeze # rubocop:disable Lint/ConstantDefinitionInBlock, RSpec/LeakyConstantDeclaration
    (part => { part.scrollIntoView({ block: "center" }); const at = part.getBoundingClientRect(), found = document.elementFromPoint(at.left + 8, at.top + at.height / 2); return found.closest("a").className.split(" ")[0] })
  JS

  it "has compact rows on a phone, where the name opens the instance and the status what is wrong (LISTS-PHONE)" do
    page.driver.browser.resize(width: 390, height: 844)
    row = "document.querySelector('.rows .tn:has(a.stt)')"
    expect(page.evaluate_script("[#{UNDER}(#{row}.querySelector('strong')), #{UNDER}(#{row}.querySelector('.stt > span > span')), #{UNDER}(#{row}.querySelector('.why')), #{UNDER}(#{row}.querySelector('.ph'))]")).to eq(%w[hit stt hit hit])
    expect(find("#instance_#{Instance.find_by!(name: "web-1").id}").text.squish).to eq("web-1 shop · 2 vCPU · 4 GB · 40 GB Not read yet").or eq("web-1 shop · 2 vCPU · 4 GB · 40 GB Healthy")
    expect(page.evaluate_script("[...document.querySelectorAll('.rows .tn')].every(row => { const name = row.querySelector('strong').getBoundingClientRect(), said = row.querySelector('.stt > span > span').getBoundingClientRect(); return name.right <= said.left && said.right <= row.querySelector('.mr').getBoundingClientRect().left })")).to be(true)
    expect(find(".ax").text.squish).to eq("Refresh Request")
    page.driver.browser.resize(width: 1400, height: 900)
    expect(page).to have_no_css(".ph").and have_link("Request instance")
  end

  it "opens a row's menu in reach, the last row's too, and closes it with Escape" do
    within("#instance_#{Instance.find_by!(name: "web-1").id}") do
      find("summary").click
      expect(page).to have_link("Resize")
    end
    clear = page.evaluate_script("(() => { const at = document.querySelector('.mr[open] li:last-child a').getBoundingClientRect(); return document.elementFromPoint(at.left + 20, at.top + 8).textContent })()")
    expect(clear).to eq("Retire")
    page.send_keys(:escape)
    expect(page).to have_no_css(".mr[open]")
  end

  it "opens and closes a row's menu by keyboard alone, and gives the focus back" do
    focused = -> { page.evaluate_script("document.activeElement.getAttribute('aria-label') || document.activeElement.textContent") }
    find("summary[aria-label='Actions for web-1']").evaluate_script("this.focus()")
    page.send_keys(:enter)
    expect(page).to have_css(".mr[open]", count: 1)
    page.send_keys(:tab)
    expect(focused.call).to eq("Resize")
    page.send_keys(:escape)
    expect(page).to have_no_css(".mr[open]")
    expect(focused.call).to eq("Actions for web-1")
  end
end
