module Runs
  # The weekly hardened image, built by Packer (FR-3.x, ADR 0005).
  class ImageBuildJob < RunJob
    job_type "image_build", arrives_in: "P3-BUILD"
    parameter :image, :choice, in: %w[debian13]
  end
end
