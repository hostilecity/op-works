# How long a run usually takes (UX-UNDER-WAY, FR-S.6), from the console's own past runs of the same work that succeeded: the
# middle one of the last few, or nil while there are too few to go by.
class UsualTime
  FROM = 20
  ENOUGH = 5

  # A change's checks and its apply are as long as what they change, so they are measured by its kind; a build by its system.
  OF_CHANGE = %w[propose apply service_propose service_apply].freeze

  def self.of(run)
    past = Run.where(job_type: run.job_type, state: "succeeded").where.not(started_at: nil).where.not(finished_at: nil)
    if OF_CHANGE.include?(run.job_type) then past = past.where("(runs.parameters->>'change_request')::bigint IN (?)", ChangeRequest.where(kind: ChangeRequest.where(id: run.parameters["change_request"]).select(:kind)).select(:id))
    elsif run.job_type == "image_build" then past = past.where("runs.parameters->>'image' = ?", run.parameters["image"])
    end
    took = past.order(id: :desc).limit(FROM).pluck(:started_at, :finished_at).map { |from, to| to - from }.sort
    took[took.size / 2] if took.size >= ENOUGH
  end

  # "under a minute", "about 6 min", or nil. Nothing while the run waits, to start or for another: how long that takes is
  # another matter.
  def self.words(run)
    return if run.nil? || run.queued? || run.ci_wait
    seconds = of(run) or return

    seconds < 1.minute ? "under a minute" : "about #{(seconds / 1.minute).round} min"
  end
end
