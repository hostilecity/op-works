# When the worker (bin/jobs) starts, runs left running by a worker that stopped are ended as interrupted (NFR-2): their
# heartbeat has stopped. A run another worker is still running keeps beating and is left alone.
#
# When a worker stops (a deploy, a restart), its running tools are interrupted first (review R71-4). Solid Queue runs
# stop hooks before it waits for jobs to finish, so each job sees its tool end, records the run as interrupted and
# returns within the shutdown timeout, instead of being cut off mid-write.
Rails.application.config.after_initialize do
  if defined?(SolidQueue)
    SolidQueue.on_start { Rails.application.executor.wrap { Runs.recover_interrupted! } }
    SolidQueue.on_worker_stop { Runs::Command.interrupt_all }
  end
end
