require "rails_helper"

# Overview (P1-OVERVIEW, FR-1.4; mockup overview.html): instances by state, what waits for approval, the newest changes.
RSpec.describe "Overview", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def tile(label) = page.at_css("section[aria-label='#{label}']").text.squish

  def instance(name, tenant: "legacy/fleet", **attributes)
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", **attributes)
  end

  def run(root: "legacy/fleet", **attributes)
    Run.create!(job_type: "plan", parameters: { "root" => root }, root:, **Run.starter_columns(Audit::SYSTEM), **attributes)
  end

  it "counts instances by state with the drifted ones, and says when there are none" do
    get root_path
    expect(tile("Instances")).to include("0 None yet")
    fleet = page.at_css("section[aria-labelledby=fleet_heading]") # agent status per instance; no scores (FR-3.2, 2026-12-06)
    expect(fleet.text).to include("scores and check-ins stay in fleet-cmdb")
    expect(fleet.at_css("a")["href"]).to eq(instances_path)
    expect(page.css("link[rel~=icon], link[rel=apple-touch-icon]").size).to eq(3) # the signed-in layout links the favicons too
    instance("a")
    instance("b")
    instance("c", power_state: "off", drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ])
    instance("d", in_state: false, power_state: nil)
    instance("gone", removed_at: Time.current)
    get root_path
    expect(tile("Instances")).to eq("Instances4 2 running 1 not created yet 1 stopped 2 drifted")
    expect(page.at_css("section[aria-label=Instances] a")["href"]).to eq(instances_path)
    expect(tile("Newest image")).to include("None built yet")
    expect(tile("Backups, last night")).to include("Phase 5")
  end

  it "lists the changes waiting for approval, each linking to its page" do
    get root_path
    expect(tile("Waiting for you")).to include("0 Nothing waits for your approval")
    changes = Array.new(4) do |i|
      ChangeRequest.create!(root: "legacy/fleet", title: "Change #{i}", state: "waiting_for_approval", files: [ { "delete" => "tf-config/projects/fleet/instance_vm#{i}.tf" } ], kind: "retire",
                            **ChangeRequest.requested_by(operator))
    end
    get root_path
    expect(tile("Waiting for you")).to eq("Waiting for you4 Retire vm0 Retire vm1 Retire vm2 and 1 more")
    expect(page.css("section[aria-label='Waiting for you'] a").pluck("href")).to eq(changes.first(3).map { change_request_path(_1) })
    get root_path(tenant: "legacy/shadetree")
    expect(tile("Waiting for you")).to start_with("Waiting for you0")
  end

  def retired(name, root: "legacy/fleet", **attributes)
    ChangeRequest.create!(root:, title: "Retire #{name}", state: "rejected", files: [ { "delete" => "#{Tenants::Roots.path(root)}/instance_#{name}.tf" } ], kind: "retire", **ChangeRequest.requested_by(operator), **attributes)
  end

  def recent = page.css("section[aria-labelledby=recent_heading] ol.acts > li")

  it "shows the five newest changes with their statuses, each opening its page, and refreshes when runs, steps or instances change" do
    run # belongs to no change: on Other activity
    get root_path
    expect(page.at_css("section[aria-labelledby=recent_heading]").text).to include("No changes yet.")
    changes = Array.new(6) { |i| retired("vm#{i}", created_at: i.minutes.ago) }
    get root_path
    expect(recent.css("a").pluck("href")).to eq(changes.first(5).map { change_request_path(_1) })
    expect(recent.first.text.squish).to start_with("Retire vm0 fleet (Legacy) Rejected")
    expect(page.css("main a[href='/activity']").map(&:text)).to eq([ "All activity →" ])
    expect(page.css("turbo-cable-stream-source").size).to eq(3)
    expect(page.at_css("meta[name='turbo-refresh-method']")["content"]).to eq("morph")
    expect(page.at_css("meta[name='turbo-refresh-scroll']")["content"]).to eq("preserve")
  end

  it "filters by its own Tenant select, and Refresh plans it and comes back here (PROJECT-PAGES)" do
    instance("a")
    instance("b", tenant: "legacy/shadetree")
    run(state: "waiting_for_approval")
    retired("web-x")
    shadetree = retired("web-y", root: "legacy/shadetree")
    get root_path(tenant: "legacy/shadetree")
    expect(tile("Instances")).to start_with("Instances1 1 running")
    expect(tile("Waiting for you")).to include("0 Nothing waits")
    expect(recent.css("a").pluck("href")).to eq([ change_request_path(shadetree) ])
    expect(page.css("main a[href='/activity?tenant=legacy%2Fshadetree']").map(&:text)).to eq([ "All activity →" ])
    expect(page.at_css("select#overview_tenant option[selected]")["value"]).to eq("legacy/shadetree")
    get root_path(tenant: "nope")
    expect(response).to redirect_to(root_path)
    expect(flash[:alert]).to eq("There is no tenant nope.")
    get root_path(tenant: "legacy/shadetree")
    expect(page.at_css("a[href^='#{new_vm_request_path}']")).to be_nil # a legacy tenant takes no new VMs
    get root_path
    expect(page.at_css("a[href='#{new_vm_request_path}']").text).to include("Request instance")
    Run.update_all(state: "succeeded")
    expect { post refresh_instances_path(tenant: "legacy/shadetree", from: "overview") }.to change(Run, :count).by(1)
    expect(response).to redirect_to(root_path(tenant: "legacy/shadetree"))
  end

  it "shows the newest image built, with its age (P3-BUILD)" do
    run = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, **Run.starter_columns(Audit::SYSTEM))
    facts = { build_run: run, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_path: "/x.ova", ova_sha256: "c" * 64 }
    Image.create!(family: "debian13", version: "debian13-2026-w46", state: "built", built_at: 10.days.ago, **facts)
    newest = Image.create!(family: "debian13", version: "debian13-2026-w47", state: "built", built_at: 3.days.ago, **facts)
    Image.create!(family: "debian13", version: "debian13-2026-w48", state: "failed", build_run: run)
    get root_path
    expect(tile("Newest image")).to include("3 days old", "debian13-2026-w47")
    expect(Nokogiri::HTML(response.body).at_css("a[href='#{image_path(newest)}']")).to be_present
  end
end
