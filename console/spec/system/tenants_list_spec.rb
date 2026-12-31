require "rails_helper"

# The Tenants list in the browser (TENANTS-LIST-V2; mockup tenants-v2.html): beside the menu, at every width between a
# phone and the drawn 1400 px, each row's status and arrow are inside it and nothing makes the page scroll sideways.
RSpec.describe "Tenants list", type: :system do
  before do
    { "shop" => [ "protected", 2701, "10.27.192.128/28" ], "a-long-name-of-24-letters" => [ "public", 2801, "10.28.192.128/28" ],
      "winterwarehousemeasuring" => [ "private", 2901, "10.29.192.128/28" ] }.each do |name, (posture, vlan_id, subnet)|
      new_tenant!(name.first(24), posture:, vlan_id:, subnet:, root_written: true, interface_identifier: "opt#{vlan_id}")
    end
    %w[web-1 worker-with-a-long-name database-1 cache-1].each do |name|
      Instance.create!(tenant: "shop", name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", num_cpus: 16, memory_mb: 131_072, disk_gb: 1200, network: "tenant", observed_at: 1.hour.ago)
    end
    routes = [ { "hostname" => "a-long-hostname.shop.example.com", "vm" => "web-1", "port" => 443, "scheme" => "https" } ]
    InstanceService.create!(tenant: "shop", name: "web-1", state: "generated", services: { "cloudflare_tunnel" => { "routes" => routes }, "backup_agent" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
    BackupCheck.create!(tenant: "shop", name: "web-1", kind: "status", state: "failed", checked_at: 1.hour.ago)
    sign_in_in_browser
    visit tenants_path
  end

  # What isn't where it should be at a width: the page's own scroll, a part outside its row, parts over each other.
  OUT_OF_PLACE = <<~JS.freeze # rubocop:disable Lint/ConstantDefinitionInBlock, RSpec/LeakyConstantDeclaration
    (() => {
      const wrong = []
      if (document.documentElement.scrollWidth > window.innerWidth) wrong.push(`the page is ${document.documentElement.scrollWidth} px wide`)
      for (const row of document.querySelectorAll(".tl .tn")) {
        const box = row.getBoundingClientRect(), list = row.parentElement.getBoundingClientRect()
        if (box.right > list.right + 1) wrong.push("a row is wider than its list")
        const parts = [...row.children].filter(part => !part.matches(".hit") && part.getClientRects().length)
        if (!row.querySelector(".stt").getClientRects().length) wrong.push("no status")
        for (const part of parts) {
          for (const inner of [part, ...part.querySelectorAll("strong, small, b, a, .stt, .none, svg")]) {
            const at = inner.getBoundingClientRect()
            if (at.width && (at.right > box.right + 1 || at.left < box.left - 1)) wrong.push(`${part.className} is outside its row`)
          }
        }
        if (getComputedStyle(row).display == "grid" && window.innerWidth > 960) parts.slice(1).forEach((part, i) => {
          const before = Math.max(...[...parts[i].querySelectorAll("strong, small, b, a, .stt, .none")].map(each => each.getBoundingClientRect().right))
          if (before > part.getBoundingClientRect().left + 1) wrong.push(`${parts[i].className} runs into ${part.className}`)
        })
      }
      return [...new Set(wrong)]
    })()
  JS

  def columns = page.evaluate_script("[...document.querySelectorAll('.tl .cols span')].filter(each => each.getClientRects().length).map(each => each.textContent)")

  it "keeps every row's status and arrow in view at every width" do
    found = [ 390, 700, 960, 961, 999, 1024, 1100, 1101, 1174, 1180, 1181, 1200, 1280, 1340, 1360, 1361, 1366, 1399, 1400, 1920 ].index_with do |width|
      page.driver.browser.resize(width:, height: 900)
      page.evaluate_script(OUT_OF_PLACE)
    end
    expect(found.reject { |_, wrong| wrong.empty? }).to eq({})
    expect([ 390, 320 ].map { rows_apart?(_1) }).to eq([ true, true ])
  end

  it "has the drawn columns from 1361 px, and what matters most below" do
    { 1400 => [ "Tenant", "Instances", "Reserved", "Public addresses", "Status" ], 1366 => [ "Tenant", "Instances", "Reserved", "Public addresses", "Status" ],
      1280 => [ "Tenant", "Instances", "Public addresses", "Status" ], 1200 => [ "Tenant", "Instances", "Public addresses", "Status" ], 1024 => %w[Tenant Instances Status], 390 => [] }.each do |width, shown|
      page.driver.browser.resize(width:, height: 900)
      expect(columns).to eq(shown), width.to_s
    end
  end
end
