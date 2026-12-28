require "rails_helper"

# The operating system of an instance (UBI-REQUEST, FR-8.5; mockups ubi-*.html): chosen first in a request, shown on its
# Settings and Instances, said by hand where it isn't known, and warned about from 90 days before its support ends.
RSpec.describe "An instance's operating system", :request_steps, :signed_in, type: :request do
  let!(:small) { InstanceType.create!(name: "S", vcpus: 1, memory_gb: 2, disk_gb: 40) }
  let(:defaults) { { family: "ubuntu2604", tenant: "shop", name: "web-1", size: small.id.to_s } }
  let(:debian) { "/rails/storage/images/debian13-2026-w50.ova" }

  before do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ label: "debian13-2026-w50", ovf_path: debian })
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    overview_tenant!("shop")
    cloudflare_checked!("example.net")
    vm_access!
  end

  def page = Nokogiri::HTML(response.body)

  def ubuntu!(**changed) = family!("ubuntu2604", enabled: true, **changed)

  def text(css) = page.at_css(css)&.text&.squish

  def systems = page.css(".rs-oses label").map { [ _1.at_css("b").text, *_1.css("span").map(&:text), _1.at_css("input")["disabled"] && "closed" ].compact }

  def error = text("#vm_request_family_error")

  describe "in a request" do
    it "offers each family that is on, none chosen, with its image, its age and its support, and the rest waits" do
      travel_to(Time.utc(2026, 12, 27, 12)) do
        family!("ubuntu2604", enabled: false)
        open_step("instance")
        expect(systems).to eq([ [ "Debian 13", "2026-w50", "Supported until August 2028" ] ]) # Ubuntu is off: not there
        ubuntu!
        open_step("instance")
        expect(systems.last).to eq([ "Ubuntu 26.04 LTS", "No image yet", "Supported until May 2031", "closed" ])
        family_image!("debian13", "debian13-2026-w52", built_at: 2.hours.ago)
        family_image!("ubuntu2604", built_at: 11.days.ago)
        open_step("instance")
        expect(systems).to eq([ [ "Debian 13", "2026-w52, built today", "Supported until August 2028" ], [ "Ubuntu 26.04 LTS", "2026-w51, 1 week old", "Supported until May 2031" ] ])
        expect(page.css(".rs-oses input[checked]")).to be_empty
        expect(page.at_css("fieldset.rs-later")["disabled"]).to be_present
      end
      travel_to(Time.utc(2028, 7, 2, 12)) do
        sign_in_operator
        Image.last.update!(built_at: 1.day.ago)
        open_step("instance")
        expect(systems.map { _1[1..] }).to eq([ [ "2026-w52, 79 weeks old", "Support ends in 60 days" ], [ "2026-w51, 1 day old", "Supported until May 2031" ] ])
      end
      travel_to(Time.utc(2028, 9, 1, 12)) do
        sign_in_operator
        open_step("instance")
        expect(systems.first).to include("Support has ended", "closed")
      end
    end

    it "is refused without one, saying only that, and with one that is unknown, off, unsupported or without an image" do
      family!("ubuntu2604", enabled: false)
      press("instance", defaults.merge(family: ""))
      follow
      expect(error).to eq("Choose an operating system")
      expect(page.css("main .field-error").size).to eq(1)
      { "arch" => "arch isn't an operating system here. Choose another", "ubuntu2604" => "Ubuntu 26.04 LTS isn't offered any more. Choose another" }.each do |family, words|
        press("instance", defaults.merge(family:))
        follow
        expect(error).to eq(words)
      end
      expect(page.at_css("fieldset.rs-later")["disabled"]).to be_nil # what was typed stays
      ubuntu!
      open_step("instance")
      expect(error).to eq("Ubuntu 26.04 LTS has no image yet. Choose another")
      expect(page.css(".rs-oses input[checked]")).to be_empty
      family_image!("ubuntu2604")
      ubuntu!(support_ends: Date.yesterday)
      open_step("instance")
      expect(error).to eq("Ubuntu 26.04 LTS's support has ended. Choose another")
      ask(review: true)
      expect(response.request.path).to end_with("/instance")
      expect(ChangeRequest.count).to eq(0)
    end

    it "opens the rest after Continue without script, finding nothing wrong with it yet" do
      press("instance", { family: "debian13" })
      follow
      expect(page.at_css("#vm_request_family_debian13")["checked"]).to be_present
      expect(page.at_css("fieldset.rs-later")["disabled"]).to be_nil
      expect(page.css("main .field-error, .rs-steps .bad")).to be_empty
      expect(page.at_css("#vm_request_tenant option[selected]")["value"]).to eq("")
      press("instance", { family: "debian13", name: "" })
      follow
      expect(text("#vm_request_name_error")).to eq("Enter a name")
    end

    it "is made with the family's guest ID and image, which a newer default doesn't change" do
      ubuntu!
      image = family_image!("ubuntu2604")
      ask(review: true)
      expect(text("#review_system")).to eq("Ubuntu 26.04 LTS 2026-w51")
      send_request
      change = ChangeRequest.sole
      expect(change.files.first["write"]).to include("guest_id" => "ubuntu64Guest", "image_ovf" => image.ova_path)
      family_image!("ubuntu2604", "ubuntu2604-2026-w52", built_at: 1.hour.ago)
      expect(change.reload.files.first["write"]["image_ovf"]).to eq(image.ova_path)
      another_request!
      ask(name: "web-2", family: "debian13")
      expect(ChangeRequest.last.files.first["write"]).to include("guest_id" => "debian11_64Guest", "image_ovf" => debian)
    end

    it "is asked again for a request begun or made before there was a choice, and kept by one made again" do
      ask(review: true, family: "debian13")
      draft.update!(form: draft.form.except("family"))
      open_step("review")
      expect(text("#review_instance_error")).to eq("Choose an operating system")
      expect(text("#review_system")).to eq("Not chosen")
      expect(page.at_css("#continue")).to be_nil

      ubuntu!
      image = family_image!("ubuntu2604")
      change = ->(path) { ChangeRequest.new(root: "shop", files: [ { "write" => { "name" => "x", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "image_ovf" => path } } ]) }
      expect([ image.ova_path, debian, "/elsewhere/x.ova", nil ].map { InstanceDraft.asked_by(change.(_1))["family"] }).to eq([ "ubuntu2604", "debian13", nil, nil ])
    end

    it "says what a change of system took from the services, on Services and on Review, until Services is saved" do
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "c" * 40)
      ubuntu!(fleet_agent_since: nil)
      family_image!("ubuntu2604")
      allow(Integrations::FleetCmdb).to receive(:ready?).and_return(true)
      allow(Integrations::FleetReleases).to receive(:for_install).and_return(Integrations::FleetReleases::Offer.new([ "0.3.0" ], nil))
      ask(review: true, family: "debian13", services: cards("docker", "fleet_agent"))
      expect(page.css(".rs-services li").pluck("id")).to eq(%w[review_docker review_fleet_agent])
      press("instance", defaults)
      words = "Fleet agent was removed: it isn’t available on Ubuntu 26.04 LTS yet."
      open_step("review")
      expect(text("#review_dropped")).to eq(words)
      expect(page.css(".rs-services li").pluck("id")).to eq(%w[review_docker])
      press("instance", defaults.merge(family: "debian13")) # back: it is there again
      open_step("review")
      expect(page.css(".rs-services li").size).to eq(2)
      press("instance", defaults)
      open_step("services")
      expect(text("#services_dropped")).to eq(words)
      press("services", cards("docker"))
      open_step("services")
      expect(page.at_css("#services_dropped")).to be_nil
      expect(draft.form["selected"]).to eq(%w[docker])
    end
  end

  describe "a waiting request" do
    let!(:totp_secret) { enrol_second_factor(operator).first }

    it "can't be approved once its system is off or its support ended, and can again after" do
      ubuntu!
      family_image!("ubuntu2604")
      ask
      change = ChangeRequest.sole
      change.update_columns(state: "waiting_for_approval", plan_hash: "f" * 64, head_sha: "e" * 40, base_sha: "d" * 40, pr_number: 7)
      expect(change.system_refusal).to be_nil
      family!("ubuntu2604", enabled: false)
      get change_request_path(change)
      expect(text("#change_notice")).to include("Ubuntu 26.04 LTS isn't offered any more.")
      expect(page.at_css("form[action='#{approve_change_request_path(change)}']")).to be_nil
      expect(page.at_css("#reject_change, form[action='#{reject_change_request_path(change)}']")).to be_present
      post approve_change_request_path(change), params: { plan_hash: "f" * 64, second_factor_code: totp_code(totp_secret) }
      expect(flash[:alert]).to eq("Nothing was approved: Ubuntu 26.04 LTS isn't offered any more.")
      expect(change.reload.approve!(actor: operator, plan_hash: "f" * 64)).to be(false)
      ubuntu!(support_ends: Date.yesterday)
      expect(change.system_refusal).to eq("Ubuntu 26.04 LTS's support has ended.")
      ubuntu!(support_ends: Date.tomorrow)
      expect(change.approve!(actor: operator, plan_hash: "f" * 64)).to be(true)
    end
  end

  describe "on an instance" do
    let(:settings) { ->(instance, **query) { get(instance_path(instance, tab: "settings", **query)) } }

    def system_fact = page.css(".facts dt").find { _1.text == "System" }.next_element

    it "shows it with its support, amber from 90 days before the end and red after, in the header, on its tenant's page and in the list too" do
      old = family_image!("debian13", "debian13-2026-w46", built_at: 6.weeks.ago)
      vm = overview_vm!("db-1", "shop", family: "debian13", ovf_path: old.ova_path)
      settings.(vm)
      expect(text("#system .setting-state")).to eq("Debian 13 · Supported until August 2028")
      expect(page.at_css("#system a, #system button")).to be_nil # it never changes
      expect(text("#rebuild .setting-state")).to eq("debian13-2026-w46 Up to date")
      family!("debian13", support_ends: Date.new(2028, 8, 1)) # a day, the same in every zone
      operator.update!(time_zone: "America/New_York")
      settings.(vm)
      expect(text("#system .setting-state")).to eq("Debian 13 · Supported until August 2028")
      operator.update!(time_zone: "UTC")
      old.update!(retired_at: Time.current)
      settings.(vm)
      expect(text("#rebuild .setting-state")).to end_with("Retired")

      { 91 => nil, 90 => "Support ends in 90 days", 1 => "Support ends in 1 day", 0 => "Support ends today" }.each do |days, words|
        family!("debian13", support_ends: Date.current + days)
        settings.(vm)
        expect(system_fact.at_css("small.ends")&.text).to eq(words)
        next unless words

        expect(text("#system .ends")).to eq(days.zero? ? words : "#{words}, on #{(Date.current + days).strftime('%-d %B %Y')}")
        get instances_path
        expect(text(".tn .ce small.ends")).to eq(words)
        get tenant_path("shop")
        expect(text(".tn .who .ends")).to eq(words.downcase_first)
      end
      family!("debian13", support_ends: Date.yesterday)
      settings.(vm)
      expect(text("#system .text-fail")).to start_with("Support ended on")
      expect(system_fact.at_css("small.bad").text).to eq("Support ended")
    end

    it "is chosen by hand where it isn't known, and changed only then, each audited" do
      vm = overview_vm!("app-1", "shop")
      settings.(vm)
      expect(text("#system .setting-state")).to eq("Unknown")
      expect(page.at_css("#system_open")["href"]).to eq(instance_path(vm, tab: "settings", dialog: "system"))
      settings.(vm, dialog: "system")
      expect(text("#system_dialog h2")).to eq("What does app-1 run?")
      expect(page.css("#system_dialog label").map { _1.text.squish }).to eq([ "Debian 13", "Ubuntu 26.04 LTS" ]) # one that is off too
      post choose_system_instance_path(vm), params: { family: "arch" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#system_family_error")).to eq("Choose an operating system")
      expect(vm.reload.family).to be_nil

      post choose_system_instance_path(vm), params: { family: "ubuntu2604" }
      expect(response).to redirect_to(instance_path(vm, tab: "settings", anchor: "system_heading"))
      expect(flash[:notice]).to eq("app-1 runs Ubuntu 26.04 LTS.")
      expect(vm.reload.family).to eq("ubuntu2604")
      chosen = AuditEvent.where(action: "instance.system_chosen").order(:id)
      expect(chosen.sole).to have_attributes(actor_label: operator.email, target_label: "app-1 in shop")

      settings.(vm, dialog: "system") # picked the wrong one (owner, 2026-12-27)
      expect(text("#system_open")).to eq("Change")
      expect(page.css("#system_dialog input[checked]").pluck("value")).to eq(%w[ubuntu2604])
      post choose_system_instance_path(vm), params: { family: "ubuntu2604" } # the same: nothing to note
      expect(chosen.count).to eq(1)
      post choose_system_instance_path(vm), params: { family: "debian13" }
      expect(vm.reload.family).to eq("debian13")
      expect(chosen.reload.map(&:changeset)).to eq([ { "system" => [ nil, "Ubuntu 26.04 LTS" ] }, { "system" => [ "Ubuntu 26.04 LTS", "Debian 13" ] } ])

      # Known from its image: never, whoever said what before.
      vm.update!(ovf_path: family_image!("debian13").ova_path)
      [ true, false ].each do |family_by_hand|
        vm.update!(family_by_hand:)
        settings.(vm, dialog: "system")
        expect(page.at_css("#system_dialog, #system_open")).to be_nil
        post choose_system_instance_path(vm), params: { family: "ubuntu2604" }
        expect(flash[:alert]).to eq("Nothing was saved: app-1 runs Debian 13.")
      end
      expect(vm.reload.family).to eq("debian13")
    end

    it "is kept by a resize, which doesn't name it" do
      image = family_image!("ubuntu2604")
      vm = overview_vm!("web-9", "shop", family: "ubuntu2604", ovf_path: image.ova_path)
      settings.(vm, dialog: "resize")
      expect(text("#resize_dialog").to_s).not_to include("Ubuntu")
      post resize_instance_path(vm), params: { resize_request: { size: "custom", vcpus: "1", memory_gb: "4", family: "debian13" } }
      expect(vm.reload.family).to eq("ubuntu2604")
    end
  end

  describe "in Needs you" do
    def item = page.css("#bell_systems ~ ul a.bell-item").map { _1.text.squish }

    it "has a system whose support ends soon or has ended once, whatever runs it, and none that nothing runs" do
      get root_path
      family!("debian13", support_ends: Date.current + 60)
      get root_path
      expect(item).to be_empty
      vm = overview_vm!("db-1", "shop", family: "debian13")
      overview_vm!("app-1", "shop") # unknown
      get root_path
      expect(item).to eq([ "Warning: Support for Debian 13 ends in 60 days db-1 See it" ])
      mine = page.css("#needs_you a").find { _1.text.include?("Support for Debian 13 ends in 60 days") }
      expect(mine.at_css("small").text).to eq("db-1")
      expect(mine["href"]).to eq(instances_path(os: "debian13"))
      %w[db-2 db-3 db-4].each { overview_vm!(_1, "shop", family: "debian13") }
      family!("debian13", support_ends: Date.yesterday)
      get root_path
      expect(item).to eq([ "Failure: Support for Debian 13 has ended db-1, db-2, db-3 and 1 more See them" ])
      Instance.where(family: "debian13").update_all(removed_at: Time.current)
      get instance_path(vm)
      expect(item).to be_empty
    end
  end
end
