require "rails_helper"

# The pages behind Images and Activity (NEW-LOOK) at every width.
RSpec.describe "The pages behind the lists", type: :system do
  let(:gates) { Runs::ImageBuildJob::GATES.keys.index_with { "ok" } }

  before { sign_in_in_browser }

  it "fits: an image to approve, with its files and packages open, and one that failed" do
    run = Run.create!(job_type: "image_build", state: "succeeded", parameters: { "image" => "debian13" }, **Run.starter_columns(Audit::SYSTEM))
    facts = { build_run: run, commit_sha: "a" * 40, iso_url: "https://cdimage.example.org/debian-cd/current/amd64/iso-cd/debian-13.3.0-amd64-netinst.iso", iso_sha256: "b" * 64, ova_sha256: "c" * 64, os_version: "13.3.0" }
    image = Image.create!(family: "debian13", version: "debian13-2026-w52", state: "built", built_at: 1.day.ago, gates:, package_count: 2, packages: "bash 5.2\n#{'a-package-with-a-long-name-' * 6}\n", ova_path: "/rails/storage/images/debian13-2026-w52/debian13-2026-w52.ova", **facts)
    failed = Image.create!(family: "debian13", version: "debian13-2026-w51", state: "failed", failure: "The root filesystem is 9 GB, not grown to the 20 GB disk", gates: gates.merge(gates.keys.last => "the root filesystem is 9 GB, not grown to the 20 GB disk"), build_run: run)
    visit "/images/#{image.id}"
    page.all("details.det > summary", minimum: 2).each(&:click)
    expect(page).to have_button("Approve and promote").and have_css("pre.img-packages")
    expect_to_fit
    visit "/images/#{failed.id}"
    expect(page).to have_css(".ask.bad", text: "This build failed")
    expect_to_fit
  end

  it "fits: a run that failed, with its log, its details open and what can be done again" do
    run = Run.create!(job_type: "plan", state: "failed", failure_reason: "error", root: "legacy/fleet", parameters: { "root" => "legacy/fleet", "a_long_parameter" => "x" * 120 }, commit_sha: "d" * 40, worker: "console-worker:42",
                      summary: "It stopped before the plan. #{'/a/long/path' * 14}", started_at: 2.minutes.ago, finished_at: 1.minute.ago, **Run.starter_columns(Audit::SYSTEM))
    RunLog.new(run).console("Failed: #{'a-line-that-has-no-spaces' * 12}")
    visit run_path(run)
    find("#technical_details > summary").click
    expect(page).to have_css("#run_failure").and have_css("#run_result").and have_css("#run_details")
    expect_to_fit
  end
end
