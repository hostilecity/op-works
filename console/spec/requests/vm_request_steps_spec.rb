require "rails_helper"

# How Request instance's steps keep what is typed, and send it once (REQUEST-STEPS; docs/backlog/specs/request-steps.md).
# None of it needs JavaScript: every example is the posts and pages of a browser without it.
RSpec.describe "Request instance: its steps", :request_steps, :signed_in, type: :request do
  let(:image) { { label: "debian13-2026-w50", ovf_path: "/rails/storage/images/debian13-2026-w50.ova" } }
  let!(:small) { InstanceType.create!(name: "S", vcpus: 1, memory_gb: 2, disk_gb: 40) }
  let(:defaults) { { family: "debian13", tenant: "shop", name: "web-1", size: small.id.to_s } }

  before do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return(image)
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    new_tenant!("shop", vlan_id: 2701, subnet: "10.27.192.0/28", interface_identifier: "opt9", root_written: true)
    cloudflare_checked!("example.net")
    vm_access!
  end

  def with_services!
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "c" * 40)
    vm_access!
  end

  def step = response.request.path.split("/").last

  def marks = page.css(".rs-steps li").map { [ _1.at_css(".l").text.squish, _1["class"].strip ] }

  it "shows where it is: done, current and to do, in words too, with only the steps reached to press" do
    open_step("instance")
    expect(marks).to eq([ [ "Instance", "now" ], [ "Volumes, to do", "todo" ], [ "Services, to do", "todo" ], [ "Review, to do", "todo" ] ])
    expect(page.at_css("[aria-current=step]").text).to include("Instance")
    expect(page.at_css("title").text).to eq("Request instance: Instance · Homelab Cloud")
    expect(page.css(".rs-steps button")).to be_empty
    ask(review: true)
    expect(marks.map(&:last)).to eq([ "done", "done", "done", "now" ])
    press("review", button: { go: "volumes" })
    follow
    expect(marks).to eq([ [ "Instance, done", "done" ], [ "Volumes", "now" ], [ "Services, done", "done" ], [ "Review, filled in", "open" ] ])
    expect(page.css(".rs-steps button").pluck("value")).to eq(%w[instance services review])
    # Enter presses the form's first button: Continue.
    expect(page.at_css("#request_step button").then { [ _1["id"], _1["name"] ] }).to eq([ "enter_continues", nil ])
  end

  it "opens Instance for a step not reached yet, and for a request that is gone, saying so when it was posted to" do
    open_step("services")
    expect(response).to redirect_to(vm_request_step_path(request_id, "instance"))
    press("volumes", volume_rows({ name: "data", size_gb: "1" }))
    follow
    expect(step).to eq("instance")
    expect(page.at_css("[role=alert]").text).to include("left for over a week")
    press("instance", defaults)
    press("volumes", {}, button: { go: "review" }) # not reached: the page's own step goes on
    expect(response).to redirect_to(vm_request_step_path(request_id, "services"))
    expect(InstanceDraft.count).to eq(1)
  end

  it "keeps everything on Back, a step in the indicator, a refusal and a reload, unfinished values too, with nothing in an address" do
    ask(review: true, name: "web-1", size: "custom", vcpus: "2", memory_gb: "4", disk_gb: "60")
    seen = []
    press("review", button: { go: "instance" })
    press("instance", { tenant: "shop", name: "No Good", size: "custom", vcpus: "x", memory_gb: "4", disk_gb: "" }, button: { go: "volumes" })
    seen << response.location
    press("volumes", volume_rows({ name: "Bad Name", size_gb: "" }), button: { go: "instance" })
    seen << response.location
    2.times do # and again, as a reload or the browser's Back reads it
      open_step("instance")
      expect(page.at_css("#vm_request_name")["value"]).to eq("no good") # a name is read in lowercase
      expect(page.at_css("#vm_request_vcpus")["value"]).to eq("x")
      expect(page.at_css("#vm_request_disk_gb")["value"]).to eq("")
      open_step("volumes")
      expect(page.at_css(".rs-row input[name$='[name]']")["value"]).to eq("Bad Name")
    end
    press("volumes", { rows: { "1" => { name: "Bad Name", size_gb: "" } } })
    follow
    expect(step).to eq("volumes")
    expect(page.at_css(".rs-row input[name$='[name]']")["value"]).to eq("Bad Name")
    expect(seen).to eq([ vm_request_step_url(request_id, "volumes"), vm_request_step_url(request_id, "instance") ])
    press("volumes", { rows: { "1" => { name: "data", size_gb: "1" } } }, button: { go: "review" })
    follow
    expect(step).to eq("instance") # a step on the way to Review has a problem: it is opened
    expect(page.css(".rs .field-error > span").map { _1.text.squish }).to match([ a_string_starting_with("Hostname must be 2 to 63"), a_string_starting_with("vCPU must be"), "Enter the disk’s size in GB" ])
    open_step("review")
    expect(marks.first).to eq([ "Instance, has a problem", "bad" ])
    expect(page.at_css("#review_instance button").text).to eq("Fix")
    expect(page.at_css("#review_instance dl").text).to include("Not chosen")
  end

  it "writes nothing on a GET, and is another operator's 404" do
    open_step("instance", tenant: "shop")
    expect { open_step("instance") }.not_to change(InstanceDraft, :count)
    press("instance", defaults)
    expect { open_step("volumes") }.not_to(change { draft.attributes })
    InstanceDraft.update_all(operator_id: create(:operator, email: "other@example.com").id)
    open_step("volumes")
    expect(response).to have_http_status(:not_found)
    press("instance", defaults)
    expect(response).to have_http_status(:not_found)
  end

  it "is still there after signing in again" do
    press("instance", defaults)
    delete sign_out_path
    open_step("volumes")
    expect(response).to redirect_to(sign_in_path)
    sign_in_with_google
    expect(response).to redirect_to(vm_request_step_path(request_id, "volumes"))
    open_step("instance")
    expect(page.at_css("#vm_request_name")["value"]).to eq("web-1")
  end

  it "saves nothing over another tab's changes, shows what was typed, and saves that on the next press" do
    with_services!
    ask(services: cards("docker"), review: true)
    old = draft.revision
    press("volumes", volume_rows({ name: "data", size_gb: "1" }))
    now = draft.revision
    expect(now).to be > old

    { "instance" => [ { **defaults, name: "web-9" }, -> { page.at_css("#vm_request_name")["value"] }, "web-9" ],
      "volumes" => [ volume_rows({ name: "other", size_gb: "2" }), -> { page.at_css(".rs-row input[name$='[name]']")["value"] }, "other" ],
      "services" => [ cards, -> { page.at_css("#vm_request_services_docker")["checked"] }, nil ] }.each do |at, (form, read, typed)|
      press(at, form, revision: old)
      expect(response).to have_http_status(:conflict)
      expect(page.at_css("#request_stale").text).to include("changed in another tab")
      expect(read.call).to eq(typed)
      expect(page.at_css("input[name=revision]")["value"]).to eq(now.to_s)
    end
    expect(draft.revision).to eq(now)
    expect([ draft.form["name"], draft.rows.sole["name"], draft.form["selected"] ]).to eq([ "web-1", "data", [ "docker" ] ])
    press("instance", { **defaults, name: "web-9" }, revision: now)
    expect(draft.form["name"]).to eq("web-9")
    press("instance", { **defaults, name: "web-9" }, revision: old) # pressed twice: the same again isn't a conflict
    expect(response).to redirect_to(vm_request_step_path(request_id, "volumes"))
  end

  it "keeps no password pasted where a secret's name goes, in the draft, on the page or in the log" do
    with_services!
    press("instance", defaults)
    press("volumes")
    log = captured_log { press("services", cards("postgres", inputs: { postgres: { app_user: "shop", app_databases: "shop", app_password: "hunter2-Correct" } })) }
    follow
    expect(page.at_css("#vm_request_inputs_postgres_app_password_error").text.squish).to eq("Type the secret's name, not its value")
    expect(page.at_css("#vm_request_inputs_postgres_app_password")).to be_nil # none is saved to choose from
    expect([ response.body, log, draft.attributes.to_json ].join).not_to include("hunter2")
    ServiceSecret.put!(name: "SHOP_DB", value: "the database password", actor: operator)
    press("services", cards("postgres", inputs: { postgres: { app_user: "shop", app_databases: "shop", app_password: "SHOP_DB" } }, backups: { choice: "none" }))
    follow
    expect(step).to eq("review")
    expect(page.css("#review_postgres .t span").map(&:text)).to eq([ "Application user: shop", "Databases: shop", "Password from SHOP_DB", "Only apps on web-1 can use it", "No backups" ])
  end

  it "keeps only the fields it knows, and refuses more text than it holds" do
    press("instance", { **defaults, admin: "1", image: "x", form: { a: "b" } })
    expect(draft.form.keys).to match_array(%w[family tenant name size accepted_for])
    [ { name: "x" * 1_001 }, { name: { nested: "y" * 40_000 } } ].each do |form|
      press("instance", { **defaults, **form })
    end
    expect(draft.form["name"]).to eq("") # a mapping where text goes is nothing
    press("instance", { **defaults, name: "x" * 1_001 })
    follow
    expect(page.at_css("[role=alert]").text).to include("more text than a request can hold. Nothing was saved.")
    expect(draft.form["name"]).to eq("")
    with_services!
    entry = "a" * 900
    expect { draft.take("services", { "shown" => "1", "inputs" => { "postgres" => { "app_user" => entry } } }) }.not_to raise_error
    rows = { "rows" => (1..28).to_h { |i| [ i.to_s, { "name" => entry, "size_gb" => entry } ] } }
    expect { draft.take("volumes", rows) }.to raise_error(InstanceDraft::TooLarge)
  end

  it "reads a draft of another release: a key it doesn't know is left out, and one that is missing is empty" do
    press("instance", defaults)
    draft.update!(form: { "family" => "debian13", "name" => "web-1", "tenant" => "shop", "size" => small.id.to_s, "colour" => "blue" }, reached: 3)
    %w[instance volumes services review].each do |at|
      open_step(at)
      expect(response).to have_http_status(:ok)
    end
    post request_deploy_key_not_needed_path(request_id)
    follow
    send_request
    expect(ChangeRequest.count).to eq(1)
  end

  it "sends what Review showed, or shows it again: another tab's save, a new image, a changed size" do
    changes = [ -> { draft.update!(form: draft.form.merge("name" => "web-2"), revision: draft.revision + 1) },
                -> { allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return(image.merge(label: "debian13-2026-w51")) },
                -> { small.update!(memory_gb: 3) } ]
    changes.each do |change|
      ask(review: true)
      seen = page.at_css("input[name=seen]")["value"]
      change.call
      send_request(seen:)
      expect(step).to eq("review")
      expect(page.at_css("#request_changed").text).to include("This request changed since you opened it. Check it again, then send it.")
      expect(ChangeRequest.count).to eq(0)
    end
    send_request
    expect(ChangeRequest.count).to eq(1)
  end

  it "checks everything again when it is sent: a name taken, a tenant filled, and what only the lock finds, are said on Review" do
    ask(review: true)
    Instance.create!(tenant: "legacy/fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true)
    send_request
    expect(page.at_css("#review_instance_error").text.squish).to eq("web-1 is already an instance in tenant fleet (Legacy). Open it")
    expect(page.at_css("#review_instance_error a").then { [ _1["href"], _1["target"] ] }).to eq([ instance_path(Instance.last), "_blank" ])
    Instance.delete_all
    open_step("review")
    allow_any_instance_of(Tenant).to receive(:vm_count).and_return(13)
    send_request
    expect(page.at_css("#review_instance_error").text).to include("shop is full")
    allow_any_instance_of(Tenant).to receive(:vm_count).and_return(1)
    open_step("review")
    allow(ChangeRequest).to receive(:propose!).and_raise(ChangeRequest::Held, "Tenant shop is held by a move")
    send_request
    expect(page.at_css("#review_error").text.squish).to eq("Tenant shop is held by a move")
    expect(page.at_css("#continue")).to be_present # once it isn't, the same press sends it
    expect(ChangeRequest.count).to eq(0)
  end

  # The console puts its own key on it: without one it could never sign in (CONSOLE-SSH-KEY).
  it "says at once that no instance can be made without Instance access, or once its test failed, and goes no further" do
    vm_access!(state: "failed")
    open_step("instance")
    expect(page.at_css("#no_access").text.squish).to eq("Instance access failed its last test, so the console couldn't sign in to the instance.Open Instance access")
    Integration.for("vm_access").destroy!
    press("instance", defaults)
    follow
    expect(page.at_css("#step_heading").text).to eq("Instance")
    expect(page.at_css("#no_access .msg").text).to eq("Instance access isn't set up, so the console couldn't sign in to the instance.")
    vm_access!
    press("instance", defaults)
    follow
    expect(page.at_css("#step_heading").text).to eq("Volumes")
  end

  it "says on Review what stopped being set up since, each with where to set it up" do
    with_services!
    ask(services: cards("docker"), review: true)
    Integration.for("vm_access").destroy!
    Integration.for("cloudflare").update_columns(last_check_state: "failed")
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return(nil)
    open_step("review")
    expect(page.css("#review_instance_error a, #review_services_error a").map { [ _1.text, _1["href"] ] })
      .to eq([ [ "Open Images", images_path ], [ "Open Cloudflare", edit_integration_path("cloudflare") ], [ "Open Instance access", edit_integration_path("vm_access") ], [ "Open Instance access", edit_integration_path("vm_access") ] ])
    expect(page.at_css("#continue")).to be_nil
  end

  # INSTANCE-RENAME: the names, DNS names and backup folder a rename holds. Each is said on Instance, on Review and when it
  # is sent, and Volumes and Services never mind it.
  describe "a name a rename holds" do
    let!(:renamed) { rename_instance!("db-1", tenant: "shop") }
    let(:change) { rename_change!(renamed, name: "db-2") }

    before { with_services! }

    def refusal = page.at_css("#vm_request_name_error, #review_instance_error")&.text&.squish

    it "refuses its old and its new name, with a link to its change, and the DNS name another instance has" do
      { "db-1" => "db-1 is already an instance in tenant shop. Open it", "db-2" => "db-2 is already part of a rename in tenant shop (change ##{change.id}). Open it" }.each do |name, words|
        ask(name:)
        expect([ step, refusal ]).to eq([ "instance", words ])
      end
      expect(page.at_css("#vm_request_name_error a")["href"]).to eq(change_request_path(change))
      change.update_columns(state: "rejected", rename_facts: change.rename_facts.merge("pull_closed" => true))
      renamed.update!(dns_name: "web-1.example.net")
      ask
      expect([ step, refusal ]).to eq([ "instance", "web-1.example.net is db-1's DNS name. Choose another name. Open it" ])
      expect(page.at_css("#vm_request_name_error a")["href"]).to eq(instance_path(renamed))
    end

    it "refuses a DNS name a tunnel may still send traffic to, and the name another's backups are kept under" do
      facts = change.rename_facts.merge("left" => { "tunnels" => [ [ "shop", "edge-1" ] ] }, "routed_dns" => [ "web-1.example.net" ], "hostnames" => [ "app.example.net" ])
      change.update_columns(state: "applied", rename_facts: facts)
      ask
      expect([ step, refusal ]).to match([ "instance", a_string_matching(/\A\S.* may still go to web-1\.example\.net: .*Open it\z/) ]) # a sentence of its own, not "Name …"
      expect(refusal).not_to start_with("Name")
      change.update_columns(rename_facts: facts.merge("left" => {}))
      InstanceService.create!(tenant: "shop", name: "db-1", state: "generated", services: { "backup_agent" => { "folder" => "web-1" } }, commit_sha: "a" * 40, synced_at: Time.current)
      ask
      expect([ step, refusal ]).to eq([ "instance", "web-1 is where db-1's backups are kept in the bucket: choose another name" ])
    end

    it "is found on Review, by the check when it is sent, and by the one under the request lock" do
      facts = change.rename_facts.merge("left" => { "tunnels" => [ [ "shop", "edge-1" ] ] }, "routed_dns" => [ "web-1.example.net" ])
      change.update_columns(state: "applied")
      ask(review: true)
      seen = page.at_css("input[name=seen]")["value"]
      change.update_columns(rename_facts: facts)
      send_request(seen:)
      expect([ step, refusal ]).to match([ "review", a_string_including("may still go to web-1.example.net") ])
      expect(page.at_css("#continue")).to be_nil

      change.update_columns(rename_facts: facts.merge("left" => {}))
      open_step("review")
      expect(page.at_css("#continue")).to be_present
      request = draft.request
      allow(RequestLock).to receive(:take).and_wrap_original do |take|
        take.call
        change.update_columns(rename_facts: facts)
      end
      expect(request.submit!(actor: operator, draft:, seen:)).to be_nil
      expect(request.errors[:name].sole).to include("may still go to web-1.example.net")
      expect(ChangeRequest.where(kind: "request")).to be_empty
    end
  end

  it "makes nothing when another tab saves between the first check and the lock" do
    ask(review: true)
    seen = page.at_css("input[name=seen]")["value"]
    sending = draft
    request = sending.request
    first = true
    allow(request).to receive(:valid?).and_wrap_original do |check|
      check.call.tap do
        InstanceDraft.find(request_id).then { _1.update!(form: _1.form.merge("name" => "web-2"), revision: _1.revision + 1) } if first
        first = false
      end
    end
    expect { request.submit!(actor: operator, draft: sending, seen:) }.to raise_error(VmRequest::Changed)
    expect(ChangeRequest.count).to eq(0)
    expect(draft.change_request).to be_nil
  end

  it "never gives a volume's id shown on a page that wasn't saved to another tab's volume, so no disk choice changes hands" do
    with_services!
    ask(services: cards("docker"), review: true)
    old = draft.revision
    press("instance", { **defaults, name: "web-2" }) # the other tab, B, moves the request on
    press("volumes", volume_rows({ name: "small-a", size_gb: "1" }), revision: old) # A's page, not saved
    shown = page.at_css("li.rs-row")["id"].delete_prefix("volume_")
    expect(draft.rows).to be_empty
    press("volumes", volume_rows({ name: "big-b", size_gb: "500" }))
    big = draft.rows.sole["id"]
    expect(big.to_s).not_to eq(shown)
    press("services", cards("docker", disks: { docker: { data_root_volume: "row:#{big}" } }))
    press("volumes", { rows: { shown => { name: "small-a", size_gb: "1" } } }) # A saves its own, in place of B's
    expect(draft.rows.map { _1["name"] }).to eq([ "small-a" ])
    expect([ shown, big.to_s ]).not_to include(draft.rows.sole["id"].to_s)
    expect(draft.request.placed("docker", "data_root_volume")).to have_attributes(state: :gone, name: "big-b")
  end

  describe "pressed twice" do
    it "makes one change, both presses ending on its page, and the browser's Back says it was requested" do
      ask(review: true)
      seen = page.at_css("input[name=seen]")["value"]
      2.times do
        press("review", button: { seen: })
        expect(response).to redirect_to(change_request_path(ChangeRequest.sole))
      end
      %w[review instance].each do |at|
        open_step(at)
        expect(page.at_css("#request_sent").text.squish).to eq("web-1 was requested.Open it")
      end
      press("instance", { **defaults, name: "web-2" }) # nor is it changed any more
      expect(response).to redirect_to(change_request_path(ChangeRequest.sole))
      expect(draft.form["name"]).to eq("web-1")
    end

    it "answers the second with the change when its first check runs just after the first took the name, and when it waited for the lock" do
      ask(review: true)
      seen = page.at_css("input[name=seen]")["value"]
      second, third = Array.new(2) { InstanceDraft.find(request_id) } # read before the first press is done
      press("review", button: { seen: })
      change = ChangeRequest.sole
      request = second.request
      expect(request.submit!(actor: operator, draft: second, seen:)).to eq(change)
      expect(request.errors[:name].sole).to include("already requested") # what it would have said
      waited = third.request
      allow(waited).to receive(:valid?).and_return(true)
      expect(waited.submit!(actor: operator, draft: third, seen:)).to eq(change)
      expect(ChangeRequest.count).to eq(1)
    end
  end

  describe "a page open since before the steps" do
    it "is kept and shown on Review, sending nothing, whichever button it was; a quiet System disk counts as not chosen" do
      with_services!
      uploads = Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.old_uploads", path: "volumes/web-old/uploads.vmdk", name: "uploads", volumes_file: "web-old", observed_at: Time.current, declared_gb: 20)
      services = { selected: { plausible: "1" }, inputs: { plausible: { hostname: "stats.example.net", data_volume: "data" }, docker: { data_root_volume: "" } }, backups: { choice: "none", at: "03:00" } }
      post vm_request_path, params: { fixed: "1", vm_request: { **defaults, volumes: { "0" => { name: "data", size_gb: "100" }, "1" => { name: "", size_gb: "" } }, attach_ids: [ uploads.id ], services: } }
      @request_id = InstanceDraft.sole.id
      expect(response).to redirect_to(vm_request_step_path(request_id, "review"))
      follow
      expect(ChangeRequest.count).to eq(0)
      expect(page.css("#review_volumes dt").map(&:text)).to eq(%w[data uploads])
      expect(page.at_css("#review_plausible .w").text.squish).to eq("Data on volume data")
      expect(page.at_css("#review_services_error").text.squish).to eq("Choose where Docker keeps its files")
      expect(draft).to be_fixed
    end

    it "refuses more than it holds, and takes a malformed one as empty" do
      post vm_request_path, params: { vm_request: { name: "x" * 1_001 } }
      expect(response).to redirect_to(new_vm_request_path)
      expect(InstanceDraft.count).to eq(0)
      post vm_request_path, params: { vm_request: "x" }
      follow
      expect(step).to eq("review")
      expect(page.at_css("#review_instance_error").text).to include("Choose an operating system") # the rest once it is
    end
  end

  it "goes a week after its last save" do
    press("instance", defaults)
    another_request!
    press("instance", defaults)
    draft.update_columns(updated_at: (1.week + 1.minute).ago)
    InstanceDraftsJob.perform_now
    expect(InstanceDraft.where(id: request_id)).to be_empty
    expect(InstanceDraft.count).to eq(1)
    expect(YAML.load_file(Rails.root.join("config/recurring.yml")).dig("production", "clear_instance_drafts", "class")).to eq("InstanceDraftsJob")
  end

  it "has a step for every problem the request can have" do
    source = Rails.root.join("app/models/vm_request.rb").read + Rails.root.join("app/models/concerns/size_fields.rb").read + Rails.root.join("app/models/request_lock.rb").read
    found = source.scan(/errors\.add\(:(\w+)/).flatten.uniq.map(&:to_sym)
    expect(VmRequest::STEP_OF.keys).to include(*found, *SizeFields::RANGES.keys)
    expect(VmRequest::STEP_OF.values.uniq).to match_array(InstanceDraft::STEPS)
  end
end
