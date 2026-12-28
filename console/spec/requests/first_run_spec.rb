require "rails_helper"

# A new console's setup steps (FIRST-RUN, FR-1.4; mockup first-run.html), and what the other pages say is missing meanwhile.
# FIRST_RUN_DUMPS=<folder> saves the pages.
RSpec.describe "A new console", :new_console, :signed_in, type: :request do
  before { Heartbeat.beat!("worker") }

  def page = Nokogiri::HTML(response.body)

  # [its key, its number or nil once done, its words, where it goes].
  def steps
    page.css("#setup_steps > li").map do |li|
      [ li["id"].delete_prefix("setup_"), li.at_css(".no").text.presence, li.at_css("small, div .stt")&.text&.squish, li.at_css("a")&.[]("href") ]
    end
  end

  def step(key) = steps.find { _1.first == key }.drop(2)

  def dump(name) = (File.write(File.join(ENV["FIRST_RUN_DUMPS"], "#{name}.html"), response.body) if ENV["FIRST_RUN_DUMPS"])

  def connect!(*providers, state: "passed", at: Time.current, **)
    providers.each do |provider|
      settings = Integrations::Catalog.fetch(provider).fields.to_h { [ _1.name, "example" ] }
      settings = { "bucket" => "tf-state-example", "prefixes" => %w[projects/ tenants/] } if provider == "state_bucket"
      Integration.find_or_initialize_by(provider:).update!(settings:, credential_box: "x", credential_set_at: 1.hour.ago, last_checked_at: at, last_check_state: state, **)
    end
  end

  def totals! = HostCapacity.create!(vcpus: 96, memory_gb: 256, disk_gb: 4000, set_by_label: "operator@example.com")

  def image!(**) = Image.create!(version: "debian13-2026-w52", family: "debian13", state: "built", ova_path: "/rails/storage/images/debian13-2026-w52.ova", built_at: Time.current, iso_sha256: "a" * 64, ova_sha256: "b" * 64, commit_sha: "c" * 40,
                                build_run: Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "succeeded", **Run.starter_columns(Audit::SYSTEM)), **)

  def change!(kind, state:, root: "shop", path: "tf-config/tenants/shop/instance_web-1.tf", **attributes)
    ChangeRequest.new(root:, title: "Create web-1", kind:, state:, files: [ { "write" => { "name" => "web-1" } } ], target_path: path, **ChangeRequest.requested_by(operator), **attributes)
                 .tap { _1.save!(validate: false) }
  end

  def ready!
    enrol_second_factor(operator)
    connect!(*%w[vsphere github_app state_bucket cloudflare vm_access opnsense vsphere_network])
    totals!
    image!(promoted_at: Time.current)
    new_tenant!("shop", root_written: true)
  end

  it "has twelve steps in order, the next with a button, and opens every one that is left" do
    get root_path
    expect([ page.at_css("h1").text, page.at_css("#setup_done").text ]).to eq([ "Set up your console", "0 of 12 done" ])
    expect(steps.map(&:first)).to eq(%w[authenticator vsphere github_app state_bucket cloudflare vm_access totals image opnsense vsphere_network tenant instance])
    expect(steps.map(&:last)).to eq([ setup_second_factor_path, *%w[vsphere github_app state_bucket cloudflare vm_access].map { edit_integration_path(_1) }, sizes_path, images_path,
                                      *%w[opnsense vsphere_network].map { edit_integration_path(_1) }, new_tenant_path, new_vm_request_path ])
    expect(page.css("#setup_steps a.btn").map { _1["aria-label"] }).to eq([ "Set up: Your authenticator app" ])
    expect(page.at_css("[aria-current=step]")["id"]).to eq("setup_authenticator")
    expect(page.css("#needs_you, .stage, #capacity_heading")).to be_empty

    enrol_second_factor(operator)
    connect!("vsphere", "github_app", "state_bucket")
    totals!
    get root_path
    dump("first-run")
    expect(page.at_css("#setup_done").text).to eq("5 of 12 done")
    expect(steps.select { _1[1].nil? }.map { [ _1.first, _1.last ] }).to eq([ [ "authenticator", nil ], [ "vsphere", nil ], [ "github_app", nil ], [ "state_bucket", nil ], [ "totals", nil ] ])
    expect(page.at_css("[aria-current=step]")["id"]).to eq("setup_cloudflare")
  end

  it "says how a connection's test is going, and counts it only once it passed" do
    enrol_second_factor(operator)
    connect!("vsphere", state: "failed", check_results: [ { "ok" => false, "text" => "No." } ])
    connect!("github_app", state: nil)
    connect!("cloudflare", last_check_run: Run.create!(job_type: "integration_check", parameters: {}, state: "running", **Run.starter_columns(Audit::SYSTEM)))
    get root_path
    expect(page.at_css("#setup_done").text).to eq("1 of 12 done")
    expect([ step("vsphere"), step("github_app"), step("cloudflare") ].map(&:first)).to eq([ "Its test failed", "Not tested yet", "Testing" ])
    expect(page.at_css("#setup_steps a.btn").text).to eq("Open")

    # It got no answer then, and has done its work since.
    connect!("vsphere", state: "failed", at: 10.minutes.ago, check_results: [ { "ok" => false, "unreachable" => true, "text" => "No answer." } ])
    allow_any_instance_of(Integration).to receive(:worked_since_test?).and_return(true)
    get root_path
    expect(page.at_css("#setup_vsphere.ok")).to be_present
  end

  it "follows the first image from its build to its promotion" do
    run = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "queued", **Run.starter_columns(Audit::SYSTEM))
    get root_path
    expect(step("image")).to eq([ "Queued", run_path(run) ])
    run.update!(state: "running")
    get root_path
    expect(step("image")).to eq([ "Building now", run_path(run) ])
    run.update!(state: "failed", failure_reason: "error", finished_at: Time.current)
    get root_path
    expect(step("image")).to eq([ "Last build failed", images_path ])
    image = image!(build_run: run)
    get root_path
    expect(step("image")).to eq([ "Built: ready to promote", image_path(image) ])
    image.update!(promoted_at: Time.current)
    run.update!(state: "succeeded", failure_reason: nil)
    get root_path
    expect(page.at_css("#setup_image.ok")).to be_present
  end

  it "follows the first tenant through its changes and the step by hand" do
    tenant = new_tenant!("shop", state: "creating")
    get root_path
    expect(step("tenant")).to eq([ "Being created", tenant_path("shop") ])
    change = change!("tenant", state: "waiting_for_approval", root: "network", path: "tf-config/tenants.json")
    tenant.update!(change_request: change)
    get root_path
    expect(step("tenant")).to eq([ "Needs you", change_request_path(change) ])
    change.update_columns(state: "applied")
    tenant.update!(state: "awaiting_assignment")
    get root_path
    expect(step("tenant")).to eq([ "Needs you", tenant_path("shop") ])
    tenant.update!(state: "ready", interface_identifier: "opt1") # but nothing can be made in it before its root is written
    get root_path
    expect(step("tenant")).to eq([ "Needs you", tenant_path("shop") ])
    tenant.update!(root_written: true)
    get root_path
    expect(page.at_css("#setup_tenant.ok")).to be_present
  end

  it "follows the first instance, and gives way to the Overview once it is there" do
    ready!
    get root_path
    expect(page.at_css("#setup_done").text).to eq("11 of 12 done")
    expect(step("instance")).to eq([ nil, new_vm_request_path ])
    change!("request", state: "rejected")
    change = change!("request", state: "waiting_for_approval")
    get root_path
    expect(step("instance")).to eq([ "Needs you", change_request_path(change) ])
    change.update_columns(state: "applied")
    # In git, but a plan hasn't seen it made.
    web = Instance.create!(tenant: "shop", name: "web-1", address: "module.web-1", in_git: true, observed_at: Time.current)
    get root_path
    expect(step("instance")).to eq([ "Starting", change_request_path(change) ])
    web.update!(in_state: true, power_state: "on")
    get root_path
    expect(page.at_css("#setup_steps")).to be_nil
    expect(page.at_css("#capacity_heading")).to be_present
  end

  it "never comes back on a console that has had an instance, whatever is off, retired or unread" do
    web = overview_vm!("web-1", "legacy/platform", power_state: "off")
    normal = lambda do
      get root_path
      expect(page.at_css("#setup_steps")).to be_nil
      get images_path
      expect(page.at_css("#build_blocked_debian13")).to be_nil
      get instances_path
      expect(page.at_css("#setup_first")).to be_nil
    end
    normal.call
    web.update!(in_state: false, power_state: nil) # what a plan reads of an empty or a wrong state
    normal.call
    web.update!(removed_at: Time.current)
    normal.call
    Integration.delete_all
    normal.call
  end

  it "says first that the worker isn't running, since no step finishes without it" do
    Heartbeat.delete_all
    get root_path
    expect(page.css("#needs_you strong").map(&:text)).to eq([ "The console's worker isn't running" ])
  end

  it "asks as many questions of the database however far setup is" do
    count = lambda do
      queries = 0
      seen = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| queries += 1 unless payload[:name].in?([ "SCHEMA", "TRANSACTION" ]) || payload[:cached] }
      get root_path
      queries
    ensure
      ActiveSupport::Notifications.unsubscribe(seen)
    end
    count.call
    few = count.call
    ready!
    5.times { |i| new_tenant!("more-#{i}", root_written: true) }
    expect(count.call).to be <= few + 2
  end

  describe "the other pages" do
    def first_link(css) = page.at_css(css).then { [ _1.text.squish, _1["href"] ] }

    it "say what is missing, with a link to it, where a button couldn't work yet" do
      get instances_path
      dump("instances")
      expect(first_link("#setup_first")).to eq([ "Set up the ESXi host first", edit_integration_path("vsphere") ])
      expect(page.css("main form[action='#{refresh_instances_path}'], main a[href='#{new_vm_request_path}']")).to be_empty
      get tenants_path
      expect(first_link("#create_tenant_refused")).to eq([ "Set up the ESXi host first", edit_integration_path("vsphere") ])
      get images_path
      dump("images")
      expect(first_link("#build_blocked_debian13")).to eq([ "Set up the ESXi host first", edit_integration_path("vsphere") ])
      expect(page.css("main form")).to be_empty
      get new_tenant_path
      dump("new-tenant")
      expect(first_link("#tenant_request_refused a")).to eq([ "Set up the ESXi host first.", edit_integration_path("vsphere") ])
      expect(page.at_css("main button[type=submit]")).to be_nil # the reason says why, linked
      get new_vm_request_path
      dump("request")
      expect(page.at_css("#request_blocked strong").text).to eq("Set up the ESXi host first")
      expect(first_link("#request_blocked a")).to eq([ "Open ESXi host", edit_integration_path("vsphere") ])
    end

    it "refuse it on the server too" do
      expect { post images_path(family: "debian13") }.not_to change(Run, :count)
      expect(flash[:alert]).to eq("Set up the ESXi host first.")
      state_bucket!
      expect { post tenants_path, params: { tenant_request: { name: "shop", posture: "public" } } }.not_to change(ChangeRequest, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "ask only for what each one needs" do
      connect!("vsphere", "github_app", "cloudflare")
      get images_path
      expect(page.css("#build_blocked_debian13")).to be_empty
      expect(page.at_css("main form")).to be_present
      connect!("state_bucket")
      get instances_path
      expect(page.at_css("main form[action='#{refresh_instances_path}']")).to be_present
      expect(first_link("#setup_first").first).to eq("Set up instance access first")
      get tenants_path
      expect(first_link("#create_tenant_refused").first).to eq("Set up OPNsense first")
      connect!("vm_access", "opnsense", "vsphere_network")
      get tenants_path
      expect(page.at_css("#create_tenant_refused")).to be_nil
      get instances_path
      expect(first_link("#setup_first")).to eq([ "Set the host's totals first", sizes_path ])
      totals!
      get instances_path
      expect(first_link("#setup_first")).to eq([ "Build an image first", images_path ])
      image!(promoted_at: Time.current)
      tenant = new_tenant!("shop", state: "ready")
      get instances_path
      expect(first_link("#setup_first")).to eq([ "Create a tenant first", tenant_path("shop") ])
      tenant.update!(root_written: true)
      HostCapacity.delete_all
      get tenant_path("shop")
      expect(first_link("#setup_first").first).to eq("Set the host's totals first")
      totals!
      get instances_path
      expect(page.at_css("main a[href='#{new_vm_request_path}']")).to be_present
      get new_vm_request_path
      expect(response).to have_http_status(:redirect)
    end
  end
end
