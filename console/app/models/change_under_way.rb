# A change that is being checked or carried out, as one line says it on the page of what it is about (UX-UNDER-WAY): what
# goes on, or what it waits for, and since when. Its steps are ChangeSteps', its words its page's.
class ChangeUnderWay
  attr_reader :page

  # page: a ChangePage of the group in_progress, and not held.
  def initialize(page) = @page = page

  def change = page.change

  # The run that is at work on it now, or that it waits to start.
  def run = @run ||= change.applying? ? change.apply_run : (following&.run || change.latest_run)

  # Whether nobody works on it yet.
  def queued? = run.nil? || run.queued?

  def since = (run&.started_at unless waiting || queued?) || run&.created_at || change.updated_at

  def words
    title = page.title
    return "#{title.now}: being rejected" if change.rejecting?
    return "#{title.now}: #{waiting}" if waiting
    return "#{title.now}: #{queued? ? 'waiting to be checked' : 'being checked'}" if change.proposing?
    return "#{title.now}: waiting to start" if queued? && !following

    [ title.doing, page.steps.doing&.downcase_first ].compact.join(": ")
  end

  private

  # The step after the apply that isn't over.
  def following = (page.steps.to_a.find(&:unfinished?) if change.applied?)

  # What its apply waits for before it goes on, or nil.
  def waiting
    return unless change.apply_wait
    return "waiting for #{page.behind ? ChangeTitle.new(page.behind).now : 'an earlier change'} to finish" if change.apply_wait == "behind"

    page.progress.split(/(?<=\.) /).first.delete_suffix(".").downcase_first
  end
end
