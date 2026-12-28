require "rails_helper"

# What the QA of 2026-12-26 found unfinished (QA-POLISH), where only a browser shows it.
RSpec.describe "Small things", type: :system do
  before do
    sample_network!
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.for(db).update!(state: "generated", services: { "docker" => {}, "postgres" => { "app_user" => "shop", "app_databases" => %w[shop_production] },
                                                                    "backup_agent" => { "method" => "pg_dump", "databases" => %w[shop_production], "interval" => "daily", "at" => "02:00" } })
    sign_in_in_browser
  end

  let(:db) { Instance.find_by!(name: "db-1") }

  def box(css) = page.evaluate_script("(({ left, top, bottom }) => ({ left, top, bottom }))(document.querySelector(arguments[0]).getBoundingClientRect())", css)

  it "keeps a tall dialog's title and buttons in view while its middle scrolls" do
    [ [ 1280, 720 ], [ 390, 700 ] ].each do |width, height|
      page.current_window.resize_to(width, height)
      visit instance_path(db, tab: "postgres", dialog: "backup_settings")
      expect(page).to have_css("dialog:modal .svc-df button")
      expect(page.evaluate_script("(d => d.scrollHeight - d.clientHeight)(document.querySelector('dialog'))")).to be > 40 # it is taller than the window
      [ 0, 9999 ].each do |at|
        page.execute_script("document.querySelector('dialog').scrollTop = arguments[0]", at)
        dialog, head, foot = [ "dialog", "dialog .svc-dh", "dialog .svc-df" ].map { box(_1) }
        expect(head["top"]).to be_within(1).of(dialog["top"])
        expect(foot["bottom"]).to be_within(1).of(dialog["bottom"])
        expect(foot["bottom"]).to be <= height
      end
    end
  end

  it "stops a field reached with Tab clear of the title and the buttons, however tall they are" do
    page.current_window.resize_to(390, 420)
    visit instance_path(db, tab: "services", install: "github_runner")
    expect(page).to have_css("dialog:modal .svc-df")
    page.execute_script("document.querySelector('dialog .svc-df').style.minHeight = '90px'") # as when its buttons take two lines
    expect(page).to have_css("dialog[style*='98px']") # the room its fields stop in follows, a moment later
    fields = page.evaluate_script("[...document.querySelectorAll('dialog .svc-db :is(input, select):not([type=hidden])')].filter((f) => f.getClientRects().length && !f.disabled).length")
    page.execute_script("document.querySelector('dialog .x').focus()")
    seen = Array.new(fields + 1) do
      page.driver.browser.keyboard.type(:Tab)
      next unless page.evaluate_script("document.activeElement.matches('.svc-db input, .svc-db select')")

      field = page.evaluate_script("(({ top, bottom }) => ({ top, bottom }))(document.activeElement.getBoundingClientRect())")
      expect(field["top"]).to be >= box("dialog .svc-dh")["bottom"]
      expect(field["bottom"]).to be <= box("dialog .svc-df")["top"]
    end
    expect(seen.compact.size).to be >= 2
  end

  it "has the volumes' headings over their columns" do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ label: "debian13-2026-w50", ovf_path: "/rails/storage/images/debian13-2026-w50.ova" })
    HostCapacity.create!(vcpus: 64, memory_gb: 256, disk_gb: 4000, set_by_label: "jane@example.com")
    InstanceType.create!(name: "S", vcpus: 1, memory_gb: 2, disk_gb: 40)
    cloudflare_checked!("example.net")
    Integration.for("vm_access").update!(settings: { user: "engineer" }, credential_box: "box", credential_set_at: Time.current)
    visit new_vm_request_path(tenant: "shop")
    choose "Debian 13"
    fill_in "Hostname", with: "shop-1"
    choose "S1 vCPU"
    find_by_id("continue").click
    click_on "Add volume"
    fill_in "Name", with: "data"
    lefts = page.evaluate_script("['.rs-row.hd > *', 'li.rs-row > :not(div)'].map((css) => [...document.querySelectorAll(css)].slice(0, 3).map((cell) => cell.getBoundingClientRect().left))")
    expect(lefts.first).to eq(lefts.last)
    page.current_window.resize_to(390, 844)
    expect(page).to have_no_css(".rs-row.hd")
  end

  it "starts a change's page at the left, as wide as Settings' cards" do
    change = ChangeRequest.new(root: "shop", title: "Retire web-1", kind: "retire", state: "rejected", files: [ { "delete" => "tf-config/tenants/shop/instance_web-1.tf" } ], target_path: "x", **ChangeRequest.requested_by(Operator.last))
    change.save!(validate: false)
    visit change_request_path(change)
    change_left, change_wide = page.evaluate_script("(b => [b.left, b.width])(document.querySelector('.chg').getBoundingClientRect())")
    visit instance_path(db, tab: "settings")
    expect(page.evaluate_script("(b => [b.left, b.width])(document.querySelector('.settings').getBoundingClientRect())")).to eq([ change_left, change_wide ])
  end
end
