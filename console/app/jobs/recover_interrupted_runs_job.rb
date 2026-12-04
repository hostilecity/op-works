# Ends runs whose worker stopped as failed with the reason interrupted (NFR-2, Runs.recover_interrupted!). Scheduled every
# minute (config/recurring.yml) and also run when the worker starts (config/initializers/solid_queue.rb). Each run is
# also the worker's heartbeat for /health (P1-DEPLOY).
class RecoverInterruptedRunsJob < ApplicationJob
  queue_as :default

  def perform
    Heartbeat.beat!("worker")
    Runs.recover_interrupted!
  end
end
