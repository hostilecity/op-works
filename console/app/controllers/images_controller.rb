# Images (NEW-LOOK, P3-BUILD, FR-3.1, ADR 0020; mockup images-v3.html): a card per image family, with its default and Build now, and
# every family's builds, newest first, each with what it recorded and its log. Build now queues a family's build, as the
# Sunday schedule does, unless that family's is already queued or running. Images serve every
# project, so no Project select filters them (PROJECT-PAGES).
class ImagesController < ApplicationController
  # Promoting is an approval (FR-S.2, FR-3.3).
  require_second_factor "promote_image", only: :promote, words: -> { "promote #{Image.find(params[:id]).version}" }, button: "Approve and promote", back: -> { image_path(params[:id]) }

  def index
    @images = Image.newest_first.select(Image.column_names - %w[packages]).limit(50) # not each build's package list
    @families = ImageFamilies.all.values
    @defaults = @families.to_h { [ _1.key, Image.default(_1.key) ] }
    @used = Instance.current.where.not(ovf_path: nil).group(:ovf_path).count
    @instances = Instance.current.where.not(family: nil).group(:family).count
    current = Image.current_paths
    @on_older = Instance.current.where(family: @families.map(&:key)).where.not(ovf_path: nil).select { _1.older_image?(current) }.map(&:family).tally
    @last_built_at = Image.built.group(:family).maximum(:built_at)
    @failed = @families.filter_map { Image.of_family(_1.key).newest_first.where.not(state: "building").first }.select(&:failed?).index_by(&:family)
    @building = Run.where(job_type: "image_build", state: %w[queued running]).order(:id).to_a.index_by { _1.parameters["image"] }
    @unstarted = @families.reject(&:enabled?).filter_map { |family| Image.unstarted_build(family.key)&.then { [ family.key, _1 ] } }.to_h
    @next_build_at = Image.next_build_at
  end

  def show
    @image = Image.find(params[:id])
    @default = Image.default(@image.family)
  end

  # New requests use it from now on; VMs already made keep the image they were created from.
  def promote
    image = Image.find(params[:id])
    if image.promote!(actor: Current.operator)
      redirect_to image_path(image), notice: "#{image.version} is the default: new requests use it. Instances already made keep their image."
    else
      return redirect_to(image_path(image), alert: "#{image.version} can't be promoted: #{image.family_label} isn't offered for new instances.") unless image.offered?

      redirect_to image_path(image), alert: "#{image.version} can't be promoted: only a built image that isn't retired or promoted already."
    end
  end

  def create
    family = ImageFamilies[params[:family]]
    return redirect_to(images_path, alert: "Choose an image family that builds.") unless family&.buildable?

    # One that is off is refused here for what the console can tell; the worker checks the rest before it builds.
    why = FirstRun.missing(:image)&.then { "#{_1.first}." } || (Image.unready(family) unless family.enabled?)
    return redirect_to(images_path, alert: why) if why

    if Image.build!(family: family.key, actor: Current.operator)
      redirect_to images_path, notice: "Queued a #{family.label} build. Builds run one at a time; its log is on Activity, under Checks and backups, and this page shows it when it ends."
    else
      redirect_to images_path, alert: "A #{family.label} build is already queued or running."
    end
  end
end
