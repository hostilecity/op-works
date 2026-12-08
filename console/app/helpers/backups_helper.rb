# The Backups card's results (P5-RUNS, FR-5.4).
module BackupsHelper
  KINDS = { "ok" => :ok, "waiting" => :warn, "problem" => :fail, "failed" => :fail }.freeze

  def backup_check_status(check, none, label: nil)
    return status(:warn, label ? "#{label}: #{none.sub(/\A[A-Z]/, &:downcase)}" : none) unless check

    status(KINDS.fetch(check.state), [ label, check.summary ].compact.join(": "))
  end
end
