require "rails_helper"

# Images (P3-BUILD, FR-3.1; mockup images.html).
RSpec.describe "Images", :signed_in, type: :request do
  include ActiveJob::TestHelper

  def page = Nokogiri::HTML(response.body)

  let(:run) { Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "succeeded", started_at: 1.hour.ago, finished_at: Time.current, **Run.starter_columns(Audit::SYSTEM)) }
  let(:facts) do
    { build_run: run, commit_sha: "a" * 40, os_version: "13.2.0", iso_sha256: "b" * 64, ova_path: "/rails/storage/images/debian13-2026-w47/debian13-2026-w47.ova",
      iso_url: "https://cdimage.debian.org/cdimage/release/13.2.0/amd64/iso-cd/debian-13.2.0-amd64-netinst.iso", ova_sha256: "c" * 64,
      packages: "auditd 1:4.0.2-2\nbase-files 13.8\ncloud-init 25.1-1\nnftables 1.1.3-1", package_count: 4, agent_version: "0.4.2" }
  end

  before { infrastructure_app!("hostilecity/op-works", actor: operator) }

  it "says how builds start before the first one" do
    get images_path
    expect(page.text).to include("No images yet", "Builds weekly, Sunday 03:00 UTC", "IMAGE_BUILD_HTTP")
  end

  it "lists builds newest first with their state, and shows one image's recorded facts and log (FR-3.1)" do
    built = Image.create!(family: "debian13", version: "debian13-2026-w47", state: "built", built_at: 1.day.ago, gates: Runs::ImageBuildJob::GATES.keys.index_with { "ok" }, **facts)
    failed = Image.create!(family: "debian13", version: "debian13-2026-w48", state: "failed", build_run: run, failure: "the ISO's SHA-256 didn't match Debian's SHA256SUMS")
    Image.create!(family: "debian13", version: "debian13-2026-w49", build_run: run)
    get images_path
    expect(page.css("tbody tr td:first-child").map { _1.text.strip }).to eq(%w[debian13-2026-w49 debian13-2026-w48 debian13-2026-w47])
    expect(page.text).to include("Building", "Failed", "didn't match Debian's SHA256SUMS", "Built", "13.2.0", "Last built")

    get image_path(built)
    expect(page.text.squish).to include("Harden (CIS-aligned role) Applied")
    expect(page.text.squish).to include("Boots Passed", "cloud-init completes Passed", "Disk grows Passed", "Agent release verifies Passed")
    expect(page.text).not_to match(/score|scan|CVE/i) # no compliance in the console (FR-3.2)
    expect(page.text).to include("Build from ISO", "debian-13.2.0-amd64-netinst.iso", "b" * 64, "c" * 64, "fleet-agent 0.4.2",
                                 "4 packages", "cloud-init 25.1-1", "by system")
    expect(page.at_css("a[href='https://github.com/hostilecity/op-works/commit/#{'a' * 40}']").text).to eq("aaaaaaa")
    expect(page.at_css("a[href='#{run_path(run)}']").text).to eq("View log →")

    get image_path(failed)
    expect(page.at_css("[role=alert]").text).to include("didn't match")
    expect(page.text).not_to include("Passed")
    failed.update!(gates: { "boots" => "ok", "cloud_init" => "ok", "disk" => "the root filesystem is 9 GB, not grown to the 20 GB disk", "agent" => "not reached" }, failed_gate: "disk")
    get image_path(failed) # the gate that failed, and why (AC-3.2)
    expect(page.text.squish).to include("Disk grows Failed the root filesystem is 9 GB, not grown to the 20 GB disk")
    expect(page.text).not_to include("Applied")
    get image_path(Image.find_by!(version: "debian13-2026-w49"))
    expect(page.text).to include("With the build")
    expect(page.at_xpath("//th[text()='Fleet agent']/following-sibling::td").text).to eq("—")
    built.update!(agent_version: nil, packages: "base-files 13.8\ncloud-init 25.1-1") # built before the role (review R94-5)
    Integration.for("github_app").update_columns(settings: {})
    get image_path(built)
    expect(page.text).to include("Not recorded", "a" * 40, "Not in this build")
    built.update!(gates: built.gates.merge("agent" => Runs::ImageBuildJob::SKIPPED)) # no release could be read (review of #337)
    get image_path(built)
    expect(page.text.squish).to include("Agent release verifies Skipped no release to verify: fleet-cmdb's releases couldn't be read")
    expect(page.text).not_to include("Applied")
  end

  it "shows a card per family, each with its own Build now and state, and both families' builds in one table (ADR 0020)" do
    ubuntu = ImageFamilies.fetch("ubuntu2604")
    allow(ImageFamilies).to receive(:all).and_return(ImageFamilies.all.merge("ubuntu2604" => ubuntu.with(enabled: true)))
    allow(ImageFamilies).to receive(:enabled_keys).and_return(%w[debian13 ubuntu2604])
    post images_path(family: "ubuntu2604")
    expect(flash[:notice]).to include("Queued a Ubuntu 26.04 LTS build")
    get images_path
    debian = page.at_css("section[aria-labelledby=family_debian13]")
    ubuntu_card = page.at_css("section[aria-labelledby=family_ubuntu2604]")
    expect(ubuntu_card.text).to include("Queued", "none yet")
    expect(ubuntu_card.at_css("button")["disabled"]).to be_present
    expect(debian.text).not_to include("Queued")
    expect(debian.at_css("button")["disabled"]).to be_nil
    expect(debian.at_css("button")["class"].split).to include("btn") # a styled button, not bare text
  end

  it "builds a family now, once: a second press while its build is queued is refused, and a family that doesn't build is (ADR 0020)" do
    expect { post images_path(family: "debian13") }.to change { Run.where(job_type: "image_build").count }.by(1)
    expect(Run.last).to have_attributes(state: "queued", started_by_label: operator.email, parameters: { "image" => "debian13" })
    expect(flash[:notice]).to include("Queued a Debian 13 build")
    post images_path(family: "debian13")
    expect(flash[:alert]).to eq("A Debian 13 build is already queued or running.")
    expect { post images_path(family: "ubuntu2604") }.not_to(change { Run.count })
    expect(flash[:alert]).to eq("Choose an image family that builds.")
    expect { post images_path }.not_to(change { Run.count })
    get images_path
    expect(page.text).to include("Queued", "Disabled in config/image_families.yml")
    expect(page.at_css("form[action='#{images_path(family: 'debian13')}'] button")["disabled"]).to be_present
    Run.last.update_columns(state: "running", started_at: Time.current)
    get images_path
    expect(page.text).to include("Building now")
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
      rows = page.css("tbody tr").to_h { |tr| [ tr.at_css("td").text.strip, tr.css("td").map { _1.text.squish } ] }
      expect(rows["debian13-2026-w46"][2..3]).to eq([ "Default", "1" ])
      expect(rows["debian13-2026-w47"][2..3]).to eq([ "Candidate", "0" ])
      expect(page.text).to include("New requests use their family's default", "retired after 8 weeks")
      expect(page.at_css("section[aria-labelledby=family_debian13]").text.squish).to include("Default imagedebian13-2026-w46")

      get image_path(candidate)
      expect(page.at_css("form[data-second-factor]")["action"]).to eq(promote_image_path(candidate))
      expect(page.text).to include("debian13-2026-w46 stays on the instances made from it")
      promote(candidate, code: "000000")
      expect(response).to have_http_status(:forbidden)
      expect(Image.default("debian13")).to eq(old)

      promote(candidate, code: totp_code(totp_secret, offset: 1))
      expect(flash[:notice]).to include("debian13-2026-w47 is the default")
      expect(Image.default("debian13")).to eq(candidate)
      expect(VmRequest.image).to eq(label: "debian13-2026-w47", ovf_path: candidate.ova_path)
      get image_path(candidate)
      expect(page.text.squish).to include("The default promoted", "by #{operator.email}")
      expect(page.at_css("form[data-second-factor]")).to be_nil
      get images_path
      expect(page.css("tbody tr").map { _1.css("td")[2].text.squish }).to eq([ "Default", "In use" ])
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
      expect(page.text).to include("Retired", "its OVA was deleted")
      expect(page.at_css("form[data-second-factor]")).to be_nil
      get images_path
      expect(page.css("tbody tr").map { _1.css("td")[2].text.squish }).to eq([ "Default", "Retired" ])
    end

    it "lists a promoted image no longer the default as built" do
      candidate.promote!(actor: operator)
      old.update_columns(promoted_at: 1.week.ago)
      get images_path
      expect(page.css("tbody tr").map { _1.css("td")[2].text.squish }).to eq([ "Default", "Built" ])
    end
  end
end
