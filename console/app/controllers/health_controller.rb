# /health (P1-DEPLOY, NFR-3): what an operator or a monitor needs to know the console is working, as JSON. 200 when
# the database answers and the worker has beaten recently, 503 otherwise. /up stays the bare liveness check that
# kamal-proxy uses. Shows no names, no secrets and nothing per project; it needs no sign-in.
class HealthController < ApplicationController
  allow_unauthenticated_access

  WORKER_STALE_AFTER = 3.minutes # the worker beats every minute (RecoverInterruptedRunsJob)

  def show
    now = Time.current
    database = database_ok?
    worker_at = database ? Heartbeat.at("worker") : nil
    worker = worker_at.present? && worker_at > now - WORKER_STALE_AFTER
    healthy = database && worker
    built_at = database ? Image.last_built_at : nil
    response.headers["Cache-Control"] = "no-store"
    render status: (healthy ? :ok : :service_unavailable), json: {
      status: healthy ? "ok" : "degraded",
      revision: ENV["APP_REVISION"].presence,
      database: { ok: database },
      worker: { ok: worker, last_heartbeat_at: worker_at&.utc&.iso8601, age_seconds: worker_at && (now - worker_at).round },
      deploy: { paused: database && DeployPause.paused?(now:) },
      # The newest image's age (P3-BUILD); nil before the first. Backups are tracked once they exist (the shape is kept).
      newest_image: { tracked: database, age_days: built_at && ((now - built_at) / 1.day).floor },
      overdue_backups: { tracked: false, count: nil, arrives_in: "P5-RUNS" }
    }
  end

  private

  def database_ok?
    ActiveRecord::Base.connection.select_value("SELECT 1") == 1
  rescue ActiveRecord::ActiveRecordError, PG::Error
    false
  end
end
