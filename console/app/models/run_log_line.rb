# One line of a run's log (P1-RUNS). Written only by RunLog, which masks every secret value first.
class RunLogLine < ApplicationRecord
  belongs_to :run, inverse_of: :log_lines
end
