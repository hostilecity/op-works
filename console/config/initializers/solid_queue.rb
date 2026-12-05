# When the worker (bin/jobs) starts, runs left running by a worker that stopped are ended as interrupted (NFR-2): their
# heartbeat has stopped. A run another worker is still running keeps beating and is left alone.
#
# When a worker stops (a deploy, a restart), its current run finishes (P1-DEPLOY): Solid Queue waits up to
# shutdown_timeout (SOLID_QUEUE_SHUTDOWN_TIMEOUT, below Docker's stop timeout in config/deploy.yml). Only a run still
# going a minute before that has its tools interrupted (review R71-4), so it is recorded as interrupted, not cut off
# by Docker's KILL.
Rails.application.config.after_initialize do
  if defined?(SolidQueue)
    SolidQueue.on_start do
      Rails.application.executor.wrap do
        Runs.recover_interrupted!
        Runs::PlanJob.sweep_workspaces! # plan files a KILL or crash left behind hold credentials (review R76-4)
        Runs::ImageBuildJob.sweep! # partial image output and preseeds a stopped build left (review R93-4)
      end
    end
    SolidQueue.on_worker_stop { Runs::Command.interrupt_before(SolidQueue.shutdown_timeout) }
  end
end
