# A sign of life from a part of the console that /health can't ask directly (P1-DEPLOY, NFR-3). The worker's recurring
# job (RecoverInterruptedRunsJob, every minute) writes "worker", which proves the worker and its scheduler both run.
class Heartbeat < ApplicationRecord
  self.primary_key = "name"

  def self.beat!(name, now: Time.current) = upsert({ name:, beat_at: now }, unique_by: :name)

  def self.at(name) = where(name:).pick(:beat_at)
end
