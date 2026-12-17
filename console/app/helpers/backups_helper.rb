# The Backups card's results (P5-RUNS, FR-5.4): a backup check's state as a status level.
module BackupsHelper
  KINDS = { "ok" => :ok, "waiting" => :warn, "problem" => :fail, "failed" => :fail }.freeze
end
