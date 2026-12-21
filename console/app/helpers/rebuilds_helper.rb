# The Settings tab's Image card and its Rebuild dialog in words (VOLUME-REBUILD; mockups settings-tab*.html; screen
# principles, owner, 2026-12-21): one line for each state, and nothing that doesn't apply to the instance.
module RebuildsHelper
  RUNNING = %i[backing_up waiting rebuilding].freeze

  def rebuild_under_way?(rebuild) = RUNNING.include?(rebuild.status&.state)

  # Whether the card offers a rebuild: nothing stops it, and none is under way.
  def rebuild_offered?(rebuild) = !rebuild_under_way?(rebuild) && rebuild.blocked.nil?

  # The dialog is open when asked for (?dialog=rebuild) and offered, or on a refused form's answer.
  def rebuild_dialog?(rebuild) = params[:dialog] == "rebuild" && (rebuild.errors.any? || rebuild_offered?(rebuild))

  def rebuild_dialog_path(instance, **) = instance_path(instance, tab: "settings", dialog: "rebuild", **)

  # The image the instance runs, by name, or nil when it isn't known.
  def running_image(instance) = instance.image&.version || File.basename(instance.ovf_path.to_s, ".ova").presence

  # Whether it runs its family's current image, or nil when either isn't known.
  def rebuild_up_to_date?(instance, rebuild) = instance.ovf_path.present? && rebuild.image ? instance.ovf_path == rebuild.image[:ovf_path] : nil

  # "PostgreSQL's and Docker's data"
  def lost_data(rebuild) = rebuild.services_losing_data.presence&.then { |titles| "#{titles.map { "#{_1}'s" }.to_sentence} data" }

  # What a rebuild keeps and doesn't, and whether it backs up first; nil when there is nothing to say.
  def rebuild_line(rebuild)
    lost = lost_data(rebuild)
    data = if lost && rebuild.volumes.any? then "Volumes are kept. #{lost} is not."
    elsif lost then "#{lost} is not kept."
    elsif rebuild.volumes.any? then "Volumes and data are kept."
    end
    [ data, ("Backed up first." if rebuild.backup?) ].compact.join(" ").presence
  end

  # Where a rebuild under way is: its words, and the run or change to look at.
  def rebuild_progress(status)
    change = status.change
    case status.state
    when :backing_up then [ "Rebuilding… backing up", status.run ]
    when :waiting then change.proposing? ? [ "Rebuilding… getting ready", change ] : [ "Rebuild is ready for your approval", change ]
    else [ rebuilding_words(change), status.run || change ]
    end
  end

  # A failed rebuild in one sentence: what state it left the instance in. Its details are the run's or the change's.
  def rebuild_failure(instance, rebuild)
    status = rebuild.status
    change = status.change
    name = instance.name
    return "#{name} was backed up, but not rebuilt." if change.nil? && status.message.to_s.start_with?(RebuildRequest::NOT_OPENED)
    return "The backup failed, so #{name} was not rebuilt." unless change
    return "#{name} was rebuilt, but its #{change.services_plan_hash ? 'services did not start' : 'setup did not finish'}." if change.applied?
    return "The rebuild failed. #{name} was not changed." if change.rebuild_identity.nil?
    return "The rebuild failed partway: #{name} is gone.#{' Its volumes are kept.' if rebuild.volumes.any?}" if status.message.to_s.start_with?("#{name} is gone:")
    return "The rebuild failed, and #{name} may be off." if change.volume_powered_off_at || status.message.to_s.start_with?("#{name} may be powered off")

    change.host_key_retrust_at ? "The rebuild failed partway. #{name} may be down until it is finished." : "The rebuild failed. #{name} was not changed."
  end

  # What Retry does after a failed rebuild: :volumes or :services, what is left of one that replaced the instance;
  # :dialog, the rebuild again when it didn't; or nil, when the change's own page is where it goes on (Plan again).
  def rebuild_retry(instance, rebuild)
    change = rebuild.status.change
    return (:dialog unless rebuild.blocked) unless change&.applied?
    return :volumes if RebuildRequest.retry_change(instance, change.id)

    :services if rebuild.status.run&.job_type == "service_install" && instance_marketplace.retry_install?
  end

  # Why it can't be rebuilt, in a few words, linked to where that is dealt with.
  def rebuild_why(instance, blocked)
    before, words, after = blocked.short.match(/\A([^\[]*)(?:\[([^\]]+)\](.*))?\z/).captures
    return before unless words

    safe_join([ before, link_to(words, rebuild_blocked_path(instance, blocked.target)), after ])
  end

  private

  # "setting up services" once the new system disk is there, or "starting" for an instance without any.
  def rebuilding_words(change)
    return "Rebuilding… new system disk" unless change.applied?

    change.services_plan_hash ? "Rebuilding… setting up services" : "Rebuilding… starting"
  end

  def rebuild_blocked_path(instance, target)
    case target
    when :disks then disks_path(instance: instance.name)
    when :images then images_path
    when Run then run_path(target)
    else change_request_path(target)
    end
  end
end
