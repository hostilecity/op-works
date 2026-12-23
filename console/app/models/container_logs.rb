# A container's last log lines, read for the request that asks and kept nowhere (SERVICE-TABS-DOCKER): it starts the run
# (Runs::ContainerLogsJob) and waits for what it hands over (SealedHandover). lines is [[time, text], …], newest last.
class ContainerLogs
  Result = Data.define(:lines, :more, :problem, :read_at)

  BUSY = "Other logs are being read. Try again in a moment.".freeze
  SLOW = "The worker didn't answer in time. Try again.".freeze

  # Whether an operator gives a code first (config/console.yml, container_logs_code). It waits for the owner's answer.
  def self.asks_code? = Rails.configuration.x.console[:container_logs_code] != false

  def self.lines(given) = Runs::ContainerLogsJob::LINES.find { _1 == given.to_i } || Runs::ContainerLogsJob::LINES.first

  def self.read(instance:, container:, lines:, actor:)
    run = nil
    text = SealedHandover.ask do |ask|
      run = Runs.start!(job_type: "container_logs", actor:, parameters: { tenant: instance.tenant, instance: instance.name, container:, lines:, ask: })
      -> { Run.where(id: run.id, state: %w[queued running]).exists? }
    end
    return none(run.reload.summary.presence || SLOW) unless text

    given = JSON.parse(text)
    return none(Runs::ContainerLogsJob.words(given["error"], run)) if given["error"]

    Result.new(lines: given["lines"], more: given["more"], problem: nil, read_at: Time.current)
  rescue SealedHandover::Busy
    none(BUSY)
  end

  def self.none(problem) = Result.new(lines: [], more: false, problem:, read_at: Time.current)
  private_class_method :none
end
