# Why a run failed, as its log says it (FAILURE-WHY; Runs::Why): the kind of cause, what it names, and which lines of the log
# say it. No text of the log. A run from before has none, and keeps what it said.
class AddCauseToRuns < ActiveRecord::Migration[8.1]
  def change = add_column(:runs, :cause, :jsonb)
end
