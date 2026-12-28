# Reboot on an instance's page and in the Instances list (INSTANCE-REBOOT; mockups instance-reboot*.html, screen
# principles): the button or the short reason in its place, one status line under the header, and what its dialog says.
module RebootsHelper
  # What the page says of the instance's latest reboot, or nil.
  def instance_reboot = defined?(@instance_reboot) ? @instance_reboot : (@instance_reboot = Reboot.shown(@instance))

  # A reboot on its way, not Check again.
  def instance_rebooting? = instance_reboot&.under_way? && !instance_reboot.look_only? || false

  # The header's state, in words: the reboot's while it runs or once it isn't known, else the last plan's.
  def instance_header_state(instance)
    return instance_power.on? ? "Starting" : "Stopping" if instance_powering? && instance_power.run.running?

    reboot = instance_reboot
    return "Rebooting" if instance_rebooting? && reboot.run.running?

    { Reboot::NOT_BACK => "Not answering", Reboot::LOST => "Unknown" }[reboot&.outcome]&.then { return _1 }
    reboot&.under_way? && reboot.look_only? ? "Unknown" : instance_state_of(instance).last
  end

  # Whether the header has Reboot, or its reason: not while one goes on, nor where the status line has its Retry or it
  # isn't known to run.
  def reboot_in_header? = instance_reboot.nil? || instance_reboot.running? || (instance_reboot.retry? && reboot_stop.present?)

  # The controller's, or, where another one shows the page again (AccessControlController), a new one.
  def reboot_request = @reboot ||= RebootRequest.new(instance: @instance)

  # Why it can't be rebooted now (RebootRequest::Stop), or nil.
  def reboot_stop = defined?(@reboot_stop) ? @reboot_stop : (@reboot_stop = reboot_request.stop)

  # The status line's words while it goes on.
  def reboot_progress(reboot)
    return "Checking whether #{reboot.name} is back" if reboot.look_only?
    return "Reboot starts after the running check" if reboot_board.read_before(reboot.run)

    reboot.run.queued? ? "Waiting to reboot" : "Rebooting"
  end

  def reboot_dialog_path(instance, tab: nil) = instance_path(instance, tab:, dialog: "reboot")

  # Whether the row menu has Reboot, read once for every row.
  def reboot_offered?(instance) = RebootRequest.new(instance:, board: reboot_board).stop.nil?

  def reboot_board = (@reboot_board ||= RebootBoard.new)

  # Hostnames in a sentence: every one up to three, else the first two and how many more.
  def hostname_list(hostnames)
    shown = hostnames.size > 3 ? hostnames.first(2) : hostnames
    parts = shown.map { tag.span(_1, class: "font-mono break-all") }
    parts << "#{hostnames.size - 2} more" if hostnames.size > 3
    to_sentence(parts, last_word_connector: " and ")
  end
end
