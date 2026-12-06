# Images (P3-BUILD, FR-3.1; mockup images.html): the weekly builds, newest first, each with what it recorded and its
# log. Build now starts one, as the Sunday schedule does, unless one is already queued or running. Images serve every
# project, so the project picker doesn't filter them.
class ImagesController < ApplicationController
  # Promoting is an approval (FR-S.2, FR-3.3): a fresh code every time, even inside the step-up window (R114-4).
  require_second_factor "promote_image", fresh: true, only: :promote

  def index
    @images = Image.newest_first.select(Image.column_names - %w[packages]).limit(50) # not each build's package list
    @default = Image.default
    @used = Instance.current.where.not(ovf_path: nil).group(:ovf_path).count
    @last_built_at = Image.last_built_at
    @building = Run.where(job_type: "image_build", state: %w[queued running]).order(:id).last
  end

  def show
    @image = Image.find(params[:id])
    @default = Image.default
  end

  # New requests use it from now on; VMs already made keep the image they were created from.
  def promote
    image = Image.find(params[:id])
    if image.promote!(actor: Current.operator)
      redirect_to image_path(image), notice: "#{image.version} is the default: new requests use it. VMs already made keep their image."
    else
      redirect_to image_path(image), alert: "#{image.version} can't be promoted: only a built image that isn't retired or promoted already."
    end
  end

  def create
    run = Image.build!(actor: Current.operator)
    if run
      redirect_to images_path, notice: "Building an image. Its log is on Activity; this page shows it when it ends."
    else
      redirect_to images_path, alert: "An image is already building: one at a time."
    end
  end
end
