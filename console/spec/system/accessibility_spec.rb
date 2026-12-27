require "rails_helper"

# Every screen, checked by axe-core at desktop and phone width (QA-ACCESSIBILITY, FR-S.6; WCAG 2.2 AA). It follows links, so a
# new screen is checked by itself; one that nothing links to is added to screens. What axe can't see is at the end: the
# keyboard's way past the menu.
RSpec.describe "Accessibility", type: :system do
  let(:operator) { Operator.find_by!(email: "operator@example.com") }
  let(:db) { Instance.find_by!(name: "db-1") }
  let(:web) { Instance.find_by!(name: "web-1") }
  let(:settled) { Instance.find_by!(name: "stats-db") }
  let(:volume) { Volume.find_by!(name: "uploads") }

  before do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ label: "debian13-2026-w50", ovf_path: "/rails/storage/images/debian13-2026-w50.ova" })
    sample_network!
    legacy_vm!("app-1", tenant: "legacy/fleet")
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.for(db).update!(state: "generated", services: { "docker" => {}, "postgres" => { "app_user" => "shop", "app_databases" => %w[shop_production], "app_password" => { "secret" => "SHOP_DB_PASSWORD" } },
                                "backup_agent" => { "method" => "pg_dump", "databases" => %w[shop_production], "interval" => "daily", "at" => "02:00" } })
    InstanceService.for(web).update!(state: "generated", services: tunnel_services(route("shop.example.net", "web-1")))
    docker_read!("db-1", tenant: "shop")
    exposed!(web, "https", "443")
    db.update!(drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ])
    Instance.find_by!(name: "web-2").update!(power_state: "off")
    SizeSample.where(name: "db-1").update_all("bytes = capacity * 0.9")
    Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.old_uploads", path: "volumes/web-old/uploads.vmdk", name: "uploads", volumes_file: "web-old", observed_at: Time.current, declared_gb: 20, recorded_gb: 20, real_gb: 20)
    HostCapacity.create!(vcpus: 64, memory_gb: 256, disk_gb: 4000, set_by_label: "jane@example.com")
    InstanceType.create!(name: "S", vcpus: 1, memory_gb: 2, disk_gb: 40)
    cloudflare_checked!("example.net")
    sign_in_in_browser
    operator.update!(time_zone: "America/New_York")
    infrastructure_app!("example/infra", actor: operator)
    vm_access!
    ServiceSecret.put!(name: "SHOP_DB_PASSWORD", value: "a long enough value", actor: operator)
    build = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "failed", failure_reason: "error", started_at: 1.hour.ago, finished_at: Time.current, **Run.starter_columns(operator))
    RunLog.new(build).console("Failed: not enough room for the image")
    Image.create!(family: "debian13", version: "debian13-2026-w50-2", state: "failed", build_run: build, os_version: "13.2.0", failure: "the root filesystem was not grown")
    # One with nothing in the way of what its Settings can do, so that each of their dialogs opens.
    docker_access!(actor: operator)
    Image.create!(family: "debian13", version: "debian13-2026-w51", state: "built", built_at: 1.day.ago, build_run: build, commit_sha: "a" * 40, os_version: "13.2.0", iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                  ova_path: "/rails/storage/images/debian13-2026-w51/debian13-2026-w51.ova", gates: Runs::ImageBuildJob::GATES.keys.index_with { "ok" }, promoted_at: 1.day.ago, promoted_by_label: "jane@example.com")
    declared!(settled, "image_ovf" => "/rails/storage/images/debian13-2026-w50/debian13-2026-w50.ova", "mac_address" => "00:50:56:00:00:01")
    data = { "name" => "data", "size_gb" => 100, "unit" => 1, "path" => "volumes/db-1/data.vmdk" }
    declared!(db, "volumes" => [ data ])
    Volume.create!(tenant: "shop", address: "module.db-1.data", path: data["path"], name: "data", instance_name: "db-1", attached_to: "db-1", observed_at: Time.current, declared_gb: 100, recorded_gb: 100, real_gb: 100)
    SizeSample.create!(tenant: "shop", name: "db-1", kind: "filesystem", subject: "/srv/data", bytes: 5.gigabytes, capacity: 100.gigabytes, taken_at: Time.current)
    Run.create!(job_type: "restore", root: "shop", parameters: { "tenant" => "shop", "instance" => "db-1", "database" => "shop_production", "into" => "shop_copy", "time" => "2026-12-20 07:00:00" }, state: "succeeded",
                summary: "Restored shop_production into shop_copy on db-1 as at 2026-12-20 07:00:00 UTC. Check it, then point the app at it or copy what you need.", started_at: 1.hour.ago, finished_at: Time.current, **Run.starter_columns(operator))
    { "waiting_for_approval" => "web-1", "failed" => "queue-1", "applied" => "cache-1" }.each do |state, name|
      tenant = Instance.find_by!(name:).tenant
      ChangeRequest.new(root: tenant, title: "Retire #{name}", kind: "retire", state:, files: [ { "delete" => "tf-config/tenants/#{tenant}/instance_#{name}.tf" } ], target_path: "tf-config/tenants/#{tenant}/instance_#{name}.tf", **ChangeRequest.requested_by(operator)).save!(validate: false)
    end
  end

  # As the console wrote its file, which its dialogs need.
  def declared!(instance, **more)
    values = { "name" => instance.name, "network" => "tenant", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => ImageFamilies.fetch("debian13").guest_id, "dns_zone" => "example.net",
               "dns_name" => instance.name, "disk_label" => "disk0", "disk_uuid" => true, **more }
    instance.update!(family: "debian13", guest_id: values["guest_id"], disk_count: 1 + Array(values["volumes"]).size, ovf_path: values["image_ovf"], mac_address: values["mac_address"], file_values: values)
  end

  # Where to start: what no link leads to from here, or only for an instance with nothing open.
  def screens
    dialogs = %w[resize rename rebuild move retire reboot stop].map { instance_path(settled, tab: "settings", dialog: _1) }
    [ root_path, instance_path(db), instance_path(db, tab: "settings"), instance_path(db, tab: "disks", dialog: "grow"), *dialogs, run_path(Run.find_by!(job_type: "restore")), tenant_path("shop"), legacy_tenant_path("fleet"), new_tenant_path,
      *%w[cloudflare opnsense github_app fleet_cmdb backup_bucket].map { edit_integration_path(_1) }, *request_steps ]
  end

  def request_steps
    visit new_vm_request_path(tenant: "shop")
    choose "Debian 13"
    fill_in "Hostname", with: "shop-1"
    choose "S1 vCPU"
    find_by_id("continue").click
    expect(page).to have_css(".rs-steps [aria-current=step]", text: "Volumes")
    %w[instance volumes services review].map { current_path.sub("volumes", _1) }
  end

  # What makes a link another screen: its page, step, tab, dialog or drawer, not which record it shows.
  def screen(path)
    uri = URI(path)
    route = Rails.application.routes.recognize_path(uri.path)
    return if route[:format] || route[:controller] == "old_paths"

    asked = Rack::Utils.parse_query(uri.query)
    asked.delete("tab") if asked["dialog"].in?(%w[reboot stop maintenance]) # the same over every tab
    [ route.slice(:controller, :action, :step, :legacy), (route[:id] if route[:controller].in?(%w[integrations runs])), asked.slice("tab", "dialog", "drawer"), asked.keys & %w[edit remove attach grow_volume delete_volume route install] ]
  rescue ActionController::RoutingError
    nil # another method's
  end

  # Whether it opens a dialog or a drawer over its page; sizes?edit= edits a row in place.
  def dialog?(path)
    asked = Rack::Utils.parse_query(URI(path).query).keys
    (asked & %w[dialog drawer remove attach grow_volume delete_volume route install edit]).any? && !path.start_with?(sizes_path)
  end

  def problems_at_both_widths(where)
    [ 1400, 390 ].flat_map do |width|
      page.driver.browser.resize(width:, height: 900)
      accessibility_problems.map { "#{where} at #{width}: #{_1}" }
    end
  ensure
    page.driver.browser.resize(width: 1400, height: 900)
  end

  # The text with a clock time, or UTC, that isn't in a <time> (LOCAL-TIME: in the reader's zone, with UTC kept), a schedule's
  # own words (LocalTimeHelper#schedule_time), a log or code. And a <time> that was escaped, which shows its tag.
  def plain_times
    page.evaluate_script(<<~'JS')
      (() => {
        const found = [], walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
        while (walker.nextNode()) {
          const text = walker.currentNode.textContent
          if (!/\b([01]?\d|2[0-3]):[0-5]\d\b|\bUTC\b|<time /.test(text)) continue
          if (walker.currentNode.parentElement.closest("time, [data-schedule], pre, code, script, style, template, option, textarea")) continue
          found.push(text.trim().slice(0, 160))
        }
        for (const element of document.querySelectorAll("[aria-label], [title]:not(time)")) {
          for (const name of ["aria-label", "title"]) if (/\bUTC\b|<time /.test(element.getAttribute(name))) found.push(`${name}: ${element.getAttribute(name)}`)
        }
        return found
      })()
    JS
  end

  it "finds nothing on any screen, at 1400 and 390 px, following every link" do
    shown, found = {}, []
    queue = screens
    while (path = queue.shift)
      next if (key = screen(path)).nil? || shown.key?(key)

      shown[key] = path
      visit path
      expect(page).to have_css("dialog:modal"), "#{path} opens no dialog" if dialog?(path)
      queue.concat page.evaluate_script("[...document.querySelectorAll('a[href]')].filter((a) => a.origin === location.origin).map((a) => a.pathname + a.search)")
      found += problems_at_both_widths(path) + plain_times.map { "#{path} writes a time without local_time: #{_1}" }
    end
    expect(found).to eq([])
    expect(shown.size).to be >= 70 # every one of them was reached
  end

  it "finds nothing on a form that says what is wrong, or asks to go past 80% of the host" do
    Integration.for("state_bucket").update!(settings: { "bucket" => "homelab-state", "prefixes" => %w[projects/ tenants/] }, credential_box: "box", credential_set_at: Time.current)
    refused = lambda do |where, css = ".field-error", &press|
      press.call
      expect(page).to have_css(css), where
      problems_at_both_widths(where)
    end
    found = refused.("Create tenant") { visit(new_tenant_path) && fill_in("Tenant name", with: "network") && click_on("Open change") }
    found += refused.("Sizes") { visit(sizes_path) && click_on("Add size") }
    found += refused.("Service secrets") { visit(service_secrets_path) && click_on("Save") }
    found += refused.("Add inbound rule") { visit(tenant_path("shop", tab: "access", drawer: "inbound")) && click_on("Open change") }
    found += refused.("Attach") { visit(disks_path(attach: volume.id)) && within("dialog") { click_on "Attach" } }
    found += refused.("Grow, past 80%", ".field-error.ask") do
      visit disks_path(grow_volume: volume.id)
      fill_in "New size", with: "2700"
      within("dialog") { click_on "Grow" }
    end
    found += refused.("Request instance") do
      visit new_vm_request_path(tenant: "shop")
      choose "Debian 13"
      choose "Custom"
      find_by_id("continue").click
    end
    found += refused.("Request instance, past 80%", "#vm_request_warning") do
      fill_in "Hostname", with: "shop-2"
      { "vCPU" => 1, "Memory" => 110, "System disk" => 40 }.each { |field, value| fill_in field, with: value }
      find_by_id("continue").click
    end
    expect(found).to eq([])
  end

  it "measures the text under a row's own link, which axe alone skips, and a select's" do
    visit disks_path
    expect(accessibility_problems).to eq([])
    page.execute_script("document.querySelector('.tn strong').style.color = '#aaa'; document.querySelector('.sel select').style.color = '#aaa'")
    expect(accessibility_problems).to contain_exactly(a_string_matching(/color-contrast: <strong.*4\.5:1/m), a_string_matching(/color-contrast: <select.*4\.5:1/m))
  end

  it "lets the first Tab skip the top bar and the menu" do
    visit disks_path
    keys = page.driver.browser.keyboard
    keys.type(:Tab)
    expect(page.evaluate_script("document.activeElement.textContent")).to eq("Skip to content")
    expect(page.evaluate_script("document.activeElement.getBoundingClientRect().top")).to be >= 0
    keys.type(:Enter)
    expect(page).to have_css("main:focus")
    keys.type(:Tab)
    expect(page.evaluate_script("document.querySelector('main').contains(document.activeElement)")).to be(true)
  end
end
