require "rails_helper"

# A route's dialogs in the browser (CLOUDFLARE-TUNNEL-SERVICE, NEW-LOOK): each opens from the row's menu, and closed gives
# the focus back to it.
RSpec.describe "Tunnel tab", type: :system do
  let(:tunnel) { Instance.create!(tenant: "legacy/fleet", name: "tunnel-1", address: "module.tunnel-1", in_git: true, in_state: true, power_state: "on", observed_at: Time.current) }

  before do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant: tunnel.tenant, name: tunnel.name, state: "generated", commit_sha: "a" * 40, synced_at: Time.current,
                            services: { "cloudflare_tunnel" => { "tunnel_name" => "shop", "routes" => [ { "hostname" => "app.example.net", "vm" => "web-1", "port" => 443, "scheme" => "https" } ] } })
    sign_in_in_browser
  end

  it "gives the focus back to a route's menu when its dialog closes" do
    visit instance_path(tunnel, tab: "cloudflare_tunnel")
    %w[Edit Remove].each do |action|
      find("[aria-label='Actions for app.example.net']").click
      find("[aria-label='#{action} app.example.net']").click
      expect(page).to have_css("#service_dialog:modal", text: "#{action} app.example.net")
      page.driver.browser.keyboard.type(:Escape)
      expect(page).to have_no_css("#service_dialog")
      expect(page.evaluate_script("document.activeElement.getAttribute('aria-label')")).to eq("Actions for app.example.net")
    end
  end
end
