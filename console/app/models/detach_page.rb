# What a Detach's page says of where it stands (VOLUME-DELETE-ATTACHED, "Where it can stop"; mockups change-detach-*.html),
# from what the change recorded before each act, never from a guess. ChangePage's, for this kind.
class DetachPage
  def initialize(change)
    @change = change
    @volume = change.volume_name
    @name = change.instance_name
  end

  # Where the volume is, now that it stopped.
  def now
    return merged_now if @change.merged?
    return "Nothing was done." if @change.touched_at.nil?
    return "#{@volume} is still attached to #{@name}." unless @change.unmounted?

    @change.detach_fact("mount_failed") ? "#{@volume} is still attached to #{@name}, but not mounted." : "#{@volume} may not be mounted on #{@name}."
  end

  # Beside Try again: what keeps waiting, or what to do first.
  def beside
    return "Other changes in #{Tenants::Roots.label(@change.root)} wait until this is done." if @change.merged?

    container = @change.detach_fact("holder").to_s[/\A(?:the )?container (\S+)\z/, 1]
    container ? "Stop #{container} first." : "Checks it again, then asks you to approve."
  end

  # What a rejected one left.
  def rejected
    return "Nothing was done." if @change.touched_at.nil?

    run = @change.mount_run
    return "#{@volume} is still attached to #{@name}." if run.nil? || run.succeeded?

    run.finished? ? "#{@volume} is still attached to #{@name}, but not mounted." : "#{@volume} is still attached to #{@name}. It is being mounted again."
  end

  # The volumes run to read, and try again, when a rejected one's volume isn't mounted.
  def unmounted_run = @change.mount_run&.then { _1 unless _1.succeeded? }

  # Off its instance, but its file was gone from the datastore.
  def file_gone = ("#{@volume} is off #{@name}, but its file is gone. Delete it on Disks." if @change.applied? && @change.detach_fact("file_gone"))

  private

  # Merged, it can only be finished.
  def merged_now
    return "#{@volume} may still be on #{@name}." if @change.detach_step == "detaching"
    return "#{@volume} is off #{@name}." if @change.detach_step == "detached"
    return "#{@volume} is still attached to #{@name}." unless @change.unmounted?
    return "#{@volume} is still attached to #{@name}, but not mounted." if @change.detach_fact("mount_failed")

    "#{@volume} is unmounted, but still on #{@name}. Everything on it is safe."
  end
end
