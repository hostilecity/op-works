# Ends runs whose worker stopped as failed with the reason interrupted (NFR-2, Runs.recover_interrupted!). Scheduled every
# minute (config/recurring.yml) and also run when the worker starts (config/initializers/solid_queue.rb).
class RecoverInterruptedRunsJob < ApplicationJob
  queue_as :default

  def perform = Runs.recover_interrupted!
end
