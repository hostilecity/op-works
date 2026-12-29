# One line of a run's log (P1-RUNS). Written only by RunLog, which masks every secret value first.
class RunLogLine < ApplicationRecord
  belongs_to :run, inverse_of: :log_lines

  FAILED = "Failed: ".freeze # how a run's last word on its failure starts (RunJob)

  scope :failed, -> { where(stream: "console").where("text LIKE ?", "#{FAILED}%") }

  # As a page and its live stream have it: a play's report can be far longer than other lines (RunLog::MAX_REPORT).
  def shown = text.length > RunLog::MAX_LINE ? "#{text.first(RunLog::MAX_LINE)}…" : text

  # What each of these failed runs said about its failure, by run id; one query for them all.
  def self.failures(run_ids)
    failed.where(run_id: run_ids).reorder(:run_id, position: :desc).pluck(Arel.sql("DISTINCT ON (run_id) run_id"), :text).to_h { |id, text| [ id, text.delete_prefix(FAILED) ] }
  end
end
