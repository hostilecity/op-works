# Images (P3-BUILD, FR-3.1; mockup images.html): the weekly builds, newest first, each with what it recorded and its
# log. Build now starts one, as the Sunday schedule does, unless one is already queued or running. Images serve every
# project, so the project picker doesn't filter them.
class ImagesController < ApplicationController
  def index
    @images = Image.newest_first.select(Image.column_names - %w[packages]).limit(50) # not each build's package list
    @last_built_at = Image.last_built_at
    @building = Run.where(job_type: "image_build", state: %w[queued running]).order(:id).last
  end

  def show
    @image = Image.find(params[:id])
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
