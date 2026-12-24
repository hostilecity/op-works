require "rails_helper"

# Images in the browser (NEW-LOOK; mockup images-v3.html).
RSpec.describe "Images", type: :system do
  it "fits at every width, with a build that failed and one on its way" do
    run = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "running", heartbeat_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
    Image.create!(family: "debian13", version: "debian13-2026-w50-2", state: "failed", build_run: run, os_version: "13.2.0", failure: "the root filesystem is 9 GB, not grown to the 20 GB disk, so instances made from it would be too small")
    Image.create!(family: "debian13", version: "debian13-2026-w51", build_run: run)
    sign_in_in_browser
    visit images_path
    expect(page).to have_css(".tn", count: 2).and have_link("Building now")
    expect_to_fit
  end
end
