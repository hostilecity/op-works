require "rails_helper"
require "fugit"

# Images (NEW-LOOK, P3-BUILD, FR-3.1; mockup images-v3.html).
RSpec.describe "Images", :signed_in, type: :request do
  include ActiveJob::TestHelper

  def page = Nokogiri::HTML(response.body)

  # The builds listed: { name => [ built, system, instances on it, status ] }.
  def builds = page.css(".tn").to_h { |row| [ row.at_css("strong").text, [ ".bt time", ".ver", ".on", ".sta" ].map { row.at_css(_1).text.squish.delete_prefix("Instances on it: ") } ] }

  def family(key) = page.at_css("section[aria-labelledby=family_#{key}]")

  # A family's card: { "Last built" => "Sunday" }.
  def facts_of(key) = family(key).css("dl > div").to_h { [ _1.at_css("dt").text, _1.at_css("dd").text.squish ] }

  let(:run) { Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "succeeded", started_at: 1.hour.ago, finished_at: Time.current, **Run.starter_columns(Audit::SYSTEM)) }
  let(:facts) do
    { build_run: run, commit_sha: "a" * 40, os_version: "13.2.0", iso_sha256: "b" * 64, ova_path: "/rails/storage/images/debian13-2026-w47/debian13-2026-w47.ova",
      iso_url: "https://cdimage.debian.org/cdimage/release/13.2.0/amd64/iso-cd/debian-13.2.0-amd64-netinst.iso", ova_sha256: "c" * 64,
      packages: "auditd 1:4.0.2-2\nbase-files 13.8\ncloud-init 25.1-1\nnftables 1.1.3-1", package_count: 4, agent_version: "0.4.2" }
  end

  before { infrastructure_app!("hostilecity/op-works", actor: operator) }

  it "says how builds start before the first one" do
    get images_path
    expect(page.at_css("h1 + p").text).to eq("A new build every week")
    expect(page.at_css("#no_images").text).to include("No images yet", "Build now")
    expect(facts_of("debian13")).to include("New instances use" => "None yet", "Last built" => "Never", "Instances" => "0")
  end

  it "says whose list an image's ISO was checked against, and that Ubuntu's was signed" do
    said = lambda do |family, version|
      get image_path(Image.create!(**facts, family:, version:, state: "built", built_at: 1.hour.ago))
      page.at_css(".only").text
    end
    expect(said.call("debian13", "debian13-2026-w47")).to eq("From Debian's SHA256SUMS; Packer checked the ISO against it before installing.")
    expect(said.call("ubuntu2604", "ubuntu2604-2026-w47")).to eq("From Ubuntu's SHA256SUMS, whose signature was checked; Packer checked the ISO against it before installing.")
  end

  it "lists builds newest first with their state, and shows one image's recorded facts and log (FR-3.1)" do
    built = Image.create!(family: "debian13", version: "debian13-2026-w47", state: "built", built_at: 1.day.ago, gates: Runs::ImageBuildJob::GATES.keys.index_with { "ok" }, **facts)
    failed = Image.create!(family: "debian13", version: "debian13-2026-w48", state: "failed", build_run: run, failure: "the ISO's SHA-256 didn't match Debian's SHA256SUMS")
    Image.create!(family: "debian13", version: "debian13-2026-w49", build_run: run)
    get images_path
    expect(builds.transform_values(&:last)).to eq("2026-w49" => "Being built", "2026-w48" => "Failed The ISO's SHA-256 didn't match Debian's SHA256SUMS", "2026-w47" => "Ready to approve")
    expect(builds["2026-w47"]).to eq([ "Yesterday", "13.2.0", "None", "Ready to approve" ])
    expect(builds["2026-w49"].first(2)).to eq([ "Today", "—" ])
    expect(page.css(".tl .ico")).to be_empty # the owner's choice, 2026-12-26
    expect(page.css(".tn .bt .lab").map { _1.text.strip }).to eq(%w[Started Started Built])
    expect(page.css(".tn a.hit").map { [ _1["href"], _1["aria-label"] ] }).to include([ image_path(built), "Open debian13-2026-w47" ])
    expect(facts_of("debian13")["Last built"]).to eq("Yesterday")

    get image_path(built)
    expect(page.at_css("#image_facts").text).to eq("Debian 13 · built yesterday by system")
    expect(page.text.squish).to include("Harden CIS-aligned role Applied")
    expect(page.text.squish).to include("Boots Passed", "cloud-init completes Passed", "Disk grows Passed", "Agent release verifies Passed")
    expect(page.text).not_to match(/score|scan|CVE/i) # no compliance in the console (FR-3.2)
    expect(page.text).to include("Build from its ISO", "debian-13.2.0-amd64-netinst.iso", "b" * 64, "c" * 64, "fleet-agent 0.4.2",
                                 "4 packages", "cloud-init 25.1-1", "by system", "Sundays at 03:00 UTC, one build at a time", "else for 8 weeks")
    expect(page.at_css("a[href='https://github.com/hostilecity/op-works/commit/#{'a' * 40}']").text).to eq("aaaaaaa")
    expect(page.at_css("a[href='#{run_path(run)}']").text).to eq("View log")

    get image_path(failed)
    expect(page.at_css("#image_facts").text).to eq("Debian 13 · started today by system")
    expect(page.at_css("[role=alert]").text).to include("didn't match")
    expect(page.text).not_to include("Passed")
    failed.update!(gates: { "boots" => "ok", "cloud_init" => "ok", "disk" => "the root filesystem is 9 GB, not grown to the 20 GB disk", "agent" => "not reached" }, failed_gate: "disk")
    get image_path(failed) # the gate that failed, and why (AC-3.2)
    expect(page.text.squish).to include("Disk grows Failed the root filesystem is 9 GB, not grown to the 20 GB disk")
    expect(page.text).not_to include("Applied")
    get image_path(Image.find_by!(version: "debian13-2026-w49"))
    expect(page.text).to include("With the build")
    expect(page.at_xpath("//dt[text()='Fleet agent']/following-sibling::dd[1]").text).to eq("—")
    built.update!(agent_version: nil, packages: "base-files 13.8\ncloud-init 25.1-1") # built before the role (review R94-5)
    Integration.for("github_app").update_columns(settings: {})
    get image_path(built)
    expect(page.text).to include("Not recorded", "a" * 40, "Not in this build")
    built.update!(gates: built.gates.merge("agent" => Runs::ImageBuildJob::SKIPPED)) # no release could be read (review of #337)
    get image_path(built)
    expect(page.text.squish).to include("Agent release verifies Skipped No release to verify: Fleet Security's releases couldn't be read")
    expect(page.text).not_to include("Applied")
  end

  it "shows the baseline gate with the others, only for a family that has it (UBI-GATES)" do
    checks = ->(image) { get(image_path(image)) && page.css(".img-steps li").map { _1.text.squish } }
    built, ubuntu = %w[debian13 ubuntu2604].map do |family|
      Image.create!(family:, version: "#{family}-2026-w47", state: "building", build_run: Image.build!(family:, actor: operator))
    end
    expect(checks.call(built).grep(/Baseline/)).to be_empty
    expect(checks.call(ubuntu)[-2..]).to eq([ "Baseline With the build", "Test instance removed With the build" ])
    ubuntu.update!(state: "failed", failed_gate: "baseline", failure: "failed the Baseline gate: snapd installed.", gates: Runs::ImageBuildJob::GATES.keys.index_with { "ok" }.merge("baseline" => "snapd installed"))
    expect(checks.call(ubuntu)[-2..]).to eq([ "Baseline Failed snapd installed", "Test instance removed Passed" ])
    expect(checks.call(ubuntu).first).to eq("Build from its ISO Built") # a check failed, not the install before it
    get images_path(family: "ubuntu2604")
    expect(page.text.squish).to include("Failed the Baseline gate: snapd installed.")
  end

  it "doesn't approve an image from before its family's baseline check, and says so (UBI-GATES)" do
    secret = enrol_second_factor(operator).first
    gates = Runs::ImageBuildJob::GATES.keys.index_with { "ok" }
    old = Image.create!(**facts, family: "ubuntu2604", version: "ubuntu2604-2026-w51", state: "built", built_at: 1.day.ago, gates: gates.except("baseline"))
    get images_path
    expect(builds["2026-w51"].last).to include("Not checked")
    get image_path(old)
    expect(page.text.squish).to include("Baseline Not checked Made before this check. Build it again to use it")
    expect(page.at_css("form[data-second-factor]")).to be_nil
    post promote_image_path(old), params: { second_factor_code: totp_code(secret) }
    expect(flash[:alert]).to eq("ubuntu2604-2026-w51 can't be promoted: it was made before the Baseline check. Build it again.")
    expect(Image.offered("ubuntu2604")).to be_nil

    checked = Image.create!(**facts, family: "ubuntu2604", version: "ubuntu2604-2026-w52", state: "built", built_at: 1.hour.ago, gates:)
    debian = Image.create!(**facts, family: "debian13", version: "debian13-2026-w52", state: "built", built_at: 1.hour.ago, gates: gates.except("baseline"))
    expect([ checked, debian ]).to all(be_candidate) # Debian's gate is off
    old.update!(promoted_at: 1.hour.ago)
    expect(old).not_to be_unchecked # one in use stays in use
  end

  it "shows a card per family, each with its own Build now and state (ADR 0020)" do
    ubuntu = ImageFamilies.fetch("ubuntu2604")
    allow(ImageFamilies).to receive(:all).and_return(ImageFamilies.all.merge("ubuntu2604" => ubuntu.with(enabled: true)))
    allow(ImageFamilies).to receive(:enabled_keys).and_return(%w[debian13 ubuntu2604])
    post images_path(family: "ubuntu2604")
    get images_path
    debian, ubuntu_card = family("debian13"), family("ubuntu2604")
    expect(ubuntu_card.at_css("a.stt")).to have_attributes(text: "Queued").and(satisfy { _1["href"] == run_path(Run.last) })
    expect(ubuntu_card.at_css("button")).to satisfy { [ _1.text, _1.key?("disabled") ] == [ "Waiting…", true ] }
    expect(debian.text).not_to include("Queued")
    expect(debian.at_css("button")["disabled"]).to be_nil
    expect(debian.at_css("button")["class"].split).to include("bo") # a styled button, not bare text
  end

  it "builds a family now, once: a second press while its build is queued starts nothing, and a family that doesn't build is (ADR 0020)" do
    expect { post images_path(family: "debian13") }.to change { Run.where(job_type: "image_build").count }.by(1)
    expect(Run.last).to have_attributes(state: "queued", started_by_label: operator.email, parameters: { "image" => "debian13" })
    expect { post images_path(family: "debian13") }.not_to(change { Run.count })
    expect { post images_path }.not_to(change { Run.count })
    expect(flash[:alert]).to eq("Choose an image family that builds.")
    stub_const("ImageFamilies::BUILDS", %w[debian])
    expect { post images_path(family: "ubuntu2604") }.not_to(change { Run.count })
    get images_path
    expect(family("ubuntu2604").at_css(".fa").text.squish).to eq("Not offered for new instances")
    expect(page.at_css("form[action='#{images_path(family: 'debian13')}'] button")["disabled"]).to be_present
    Run.last.update_columns(state: "running", started_at: Time.current)
    get images_path
    expect([ family("debian13").at_css("a.stt").text, family("debian13").at_css("button").text ]).to eq([ "Building now", "Building…" ])
  end

  describe "a family that is off" do
    before do
      allow_any_instance_of(Integration).to receive(:set_up?).and_return(true)
      family!("ubuntu2604", enabled: false)
    end

    def card = family("ubuntu2604").at_css(".fa").text.squish

    it "builds only when asked, with no next build and nothing said of when" do
      get images_path
      expect(card).to eq("Not offered for new instances Build now")
      expect(facts_of("ubuntu2604")).not_to have_key("Next build")
      expect { post images_path(family: "ubuntu2604") }.to change { Run.where(job_type: "image_build").count }.by(1)
      expect(Run.last).to have_attributes(state: "queued", started_by_label: operator.email, parameters: { "image" => "ubuntu2604" })
      get images_path
      expect(card).to eq("Not offered for new instances Queued Waiting…")
      expect(page.css("turbo-cable-stream-source").map { _1["signed-stream-name"] }).to eq(%i[images runs].map { Turbo::StreamsChannel.signed_stream_name(_1) }) # a refused one makes no image
      expect(family("debian13").at_css("button")["disabled"]).to be_nil
      expect { post images_path(family: "debian13") }.to change { Run.where(job_type: "image_build").count }.by(1) # Debian's isn't held up
    end

    it "gives way to a weekly family's build, and says what isn't set up" do
      debian = Image.build!(family: "debian13", actor: operator)
      expect { post images_path(family: "ubuntu2604") }.not_to(change { Run.count })
      expect(flash[:alert]).to eq("Debian 13 is building. Build Ubuntu 26.04 LTS when it's done.")
      debian.update_columns(state: "succeeded", finished_at: Time.current)
      allow_any_instance_of(Integration).to receive(:set_up?) { |integration| integration.provider != "vsphere" }
      expect { post images_path(family: "ubuntu2604") }.not_to(change { Run.count })
      expect(flash[:alert]).to eq("Set up #{Integration.for('vsphere').label} in Settings first.")
    end

    it "links to a build that stopped before it made an image, until the next" do
      failed = Image.build!(family: "ubuntu2604", actor: operator)
      failed.update_columns(state: "failed", failure_reason: "error", finished_at: Time.current)
      get images_path
      expect(family("ubuntu2604").at_css("a.stt")).to have_attributes(text: "Build didn't start").and(satisfy { _1["href"] == run_path(failed) })
      Image.create!(**facts, family: "ubuntu2604", version: "ubuntu2604-2026-w47", state: "failed", build_run: failed, failure: "x")
      get images_path
      expect(family("ubuntu2604").css("a.stt").map(&:text)).to eq([ "Last build failed" ])
    end

    it "keeps its image out of everything that instances are made from" do
      secret = enrol_second_factor(operator).first
      image = Image.create!(**facts, family: "ubuntu2604", version: "ubuntu2604-2026-w47", state: "built", built_at: 1.day.ago)
      get images_path
      expect(builds["2026-w47"].last).to eq("Not offered")
      get image_path(image)
      expect(page.at_css("form[data-second-factor]")).to be_nil
      expect(page.css("dt").map(&:text)).not_to include("Schedule")
      post promote_image_path(image), params: { second_factor_code: totp_code(secret) }
      expect(flash[:alert]).to eq("ubuntu2604-2026-w47 can't be promoted: Ubuntu 26.04 LTS isn't offered for new instances.")
      expect(image.reload.promoted_at).to be_nil

      image.update!(promoted_at: Time.current) # one promoted before its family was turned off
      expect(Image.offered("ubuntu2604")).to be_nil
      expect(VmRequest.image("ubuntu2604")).to be_nil
      instance = Instance.create!(tenant: "legacy/fleet", name: "web-1", address: "module.web-1", ovf_path: image.ova_path, family: "ubuntu2604")
      expect(RebuildRequest.new(instance:).image).to be_nil
    end
  end

  describe "promotion (P3-PROMOTE, FR-3.3)" do
    let!(:totp_secret) { enrol_second_factor(operator).first }
    let(:gates) { Runs::ImageBuildJob::GATES.keys.index_with { "ok" } }
    let!(:old) { Image.create!(family: "debian13", version: "debian13-2026-w46", state: "built", built_at: 3.weeks.ago, gates:, **facts, ova_path: "/rails/storage/images/debian13-2026-w46/debian13-2026-w46.ova") }
    let!(:candidate) { Image.create!(family: "debian13", version: "debian13-2026-w47", state: "built", built_at: 1.day.ago, gates:, **facts) }

    def promote(image, code: totp_code(totp_secret)) = post promote_image_path(image), params: { second_factor_code: code }

    it "promotes a candidate with a second factor, and new requests use it from then on (AC-3.3)" do
      old.promote!(actor: operator)
      Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", ovf_path: old.ova_path)
      get images_path
      expect(builds["2026-w46"].last(2)).to eq([ "1", "In use for new instances" ])
      expect(builds["2026-w47"].last(2)).to eq([ "None", "Ready to approve" ])
      expect(family("debian13").at_css("dd a")).to have_attributes(text: "2026-w46").and(satisfy { _1["href"] == image_path(old) })

      get image_path(candidate)
      expect(page.at_css("form[data-second-factor]")["action"]).to eq(promote_image_path(candidate))
      expect(page.at_css("form[data-second-factor] p").text).to eq("It passed every check. 2026-w46 stays on the instances made from it.")
      candidate.update!(packages: "base-files 13.8")
      get image_path(candidate)
      expect(page.at_css("form[data-second-factor] p").text).to eq("It passed every check, but hardening wasn't in this build. 2026-w46 stays on the instances made from it.")
      promote(candidate, code: "000000")
      expect(response).to have_http_status(:forbidden)
      expect(Image.default("debian13")).to eq(old)

      promote(candidate, code: totp_code(totp_secret, offset: 1))
      expect(flash[:notice]).to include("debian13-2026-w47 is the default")
      expect(Image.default("debian13")).to eq(candidate)
      expect(VmRequest.image("debian13")).to include(label: "debian13-2026-w47", ovf_path: candidate.ova_path)
      get image_path(candidate)
      expect(page.text.squish).to include("In use for new instances", "Approved", "by #{operator.email}")
      expect(page.at_css("form[data-second-factor]")).to be_nil
      get images_path
      expect(builds.transform_values(&:last)).to eq("2026-w47" => "In use for new instances", "2026-w46" => "Replaced")
    end

    # The page used to say no code was needed within minutes of one, and the post was then refused.
    it "asks for a code once a session (owner, 2026-12-22)" do
      get image_path(old)
      expect_second_factor_form(page.at_css("form[data-second-factor]"), "promote debian13-2026-w46")
      promote(old)
      post promote_image_path(candidate)
      expect(Image.default("debian13")).to eq(candidate)
    end

    it "refuses an image that isn't a candidate, and says a retired one is retired" do
      candidate.promote!(actor: operator)
      promote(candidate)
      expect(flash[:alert]).to include("can't be promoted")
      old.update!(retired_at: 1.hour.ago)
      get image_path(old)
      expect(page.text).to include("Retired", "its file was deleted")
      expect(page.at_css("form[data-second-factor]")).to be_nil
      get images_path
      expect(builds.transform_values(&:last)).to eq("2026-w47" => "In use for new instances", "2026-w46" => "Retired")
    end

    it "asks for no approval of a build older than the one in use" do
      candidate.promote!(actor: operator)
      get images_path
      expect(builds["2026-w46"].last).to eq("Not approved")
    end
  end

  describe "the days" do
    let(:now) { Time.utc(2026, 12, 27, 3, 30) } # a Sunday, after its build started

    around { |example| travel_to(now) { example.run } }

    it "says each build's day plainly, when the next build is, and how many instances have the system" do
      { "w40" => Time.utc(2025, 12, 1), "w50" => Time.utc(2026, 12, 13, 4), "w51" => Time.utc(2026, 12, 22, 4), "w52" => Time.utc(2026, 12, 26, 4) }.each do |week, built_at|
        Image.create!(family: "debian13", version: "debian13-2026-#{week}", state: "built", built_at:, created_at: built_at, **facts)
      end
      2.times { |i| Instance.create!(tenant: "legacy/fleet", name: "web-#{i}", address: "module.web-#{i}", family: "debian13") }
      Instance.create!(tenant: "legacy/fleet", name: "old", address: "module.old")
      get images_path
      expect(builds.values.map(&:first)).to eq([ "Yesterday", "Tuesday", "13 December", "1 December 2025" ])
      expect(facts_of("debian13")).to include("Next build" => "Sunday, 3 January", "Instances" => "2")
      Operator.sole.update!(time_zone: "America/New_York")
      get images_path
      expect(facts_of("debian13")).to include("Next build" => "Saturday, 2 January") # 22:00 there
      expect(family("debian13").css("time").last["title"]).to eq("3 Jan 03:00 UTC")
    end

    it "is when the schedule starts them" do
      schedule = YAML.load_file(Rails.root.join("config/recurring.yml")).dig("production", "build_image", "schedule")
      [ now, now - 31.minutes ].each { |at| expect(Image.next_build_at(at)).to eq(Fugit.parse(schedule).next_time(at).to_utc_time) }
      expect(Image.next_build_at(now - 31.minutes)).to eq(Time.utc(2026, 12, 27, 3))
    end
  end

  it "says on its system's card when the newest build failed, until one runs or passes" do
    make = ->(week, state, **more) { Image.create!(family: "debian13", version: "debian13-2026-w#{week}", state:, created_at: week.weeks.from_now - 1.year, **facts, **more) }
    make.(46, "built", built_at: 3.weeks.ago)
    failed = make.(47, "failed", failure: "A security check didn't pass")
    said = -> { get(images_path) && family("debian13").at_css("a.stt")&.then { [ _1.text.squish, _1["href"] ] } }
    expect(said.call).to eq([ "Last build failed", image_path(failed) ])
    make.(48, "built", built_at: 1.day.ago)
    expect(said.call).to be_nil
  end

  it "reads as many builds in as many queries" do
    count = lambda do
      total = 0
      ActiveSupport::Notifications.subscribed(->(*, payload) { total += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }, "sql.active_record") { get images_path }
      total
    end
    add = ->(i) { Image.create!(family: "debian13", version: "debian13-2026-w#{i}", state: "built", built_at: i.hours.ago, **facts) }
    add.(10)
    count.call
    few = count.call
    (11..18).each { add.(_1) }
    expect(count.call).to eq(few)
  end
end
