# The image families of config/image_families.yml, one of them changed for an example, and an image of one (UBI-REQUEST).
module ImageFamilyRecords
  def family!(key, **changed)
    all = ImageFamilies.all
    allow(ImageFamilies).to receive(:all).and_return(all.merge(key => all.fetch(key).with(**changed)))
  end

  def family_image!(family, version = "#{family}-2026-w51", built_at: 3.days.ago, promoted_at: built_at, **)
    build = Run.create!(job_type: "image_build", state: "succeeded", parameters: { "image" => family }, **Run.starter_columns(Audit::SYSTEM))
    Image.create!(family:, version:, state: "built", build_run: build, built_at:, promoted_at:, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64, ova_path: "/rails/storage/images/#{version}/#{version}.ova", **)
  end
end

RSpec.configure { |config| config.include ImageFamilyRecords }
