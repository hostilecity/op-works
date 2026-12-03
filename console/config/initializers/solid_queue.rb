# When the worker (bin/jobs) starts, runs left running by a worker that stopped are ended as interrupted (NFR-2): their
# heartbeat has stopped. A run another worker is still running keeps beating and is left alone.
Rails.application.config.after_initialize do
  SolidQueue.on_start { Rails.application.executor.wrap { Runs.recover_interrupted! } } if defined?(SolidQueue)
end
