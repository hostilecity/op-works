module Runs
  # Keeps the runs that mount volumes or start containers off an instance while a volume is being detached from it
  # (VOLUME-DELETE-ATTACHED, "Runs on the instance"): one could mount the volume again, or start a container that uses it.
  # Backups, restores, checks and reads go on. The Detach claims the instance only while none is queued or running, and one
  # that starts later finds the claim, both under one lock.
  module DetachBlock
    BY_INSTANCE = %w[volumes services_restart postgres_upgrade].freeze
    BY_CHANGE = %w[service_install service_apply].freeze

    module_function

    # Those queued or running on the instance, oldest first.
    def going(tenant, name)
      runs = Run.where(job_type: BY_INSTANCE + BY_CHANGE, state: %w[queued running], root: tenant).order(:id).to_a
      runs.select { on(_1) == name }
    end

    # Records that the Detach is about to unmount its volume, unless one of them is going. Whether it did. The block: whether one that
    # is going waits for the Detach, so it doesn't count.
    def claim!(change, &waits)
      Run.transaction do
        lock(change.root, change.instance_name)
        next false if going(change.root, change.instance_name).any? { !waits&.call(_1) }

        change.detach_step!("unmounting", unmounted: true)
        true
      end
    end

    # The Detach that has the instance, or nil.
    def on_instance(tenant, name)
      Run.transaction do
        lock(tenant, name)
        ChangeRequest.detaching_on(tenant, name)
      end
    end

    # A run about to start its work: refused while a Detach has its instance. A services change's apply asks for itself, as
    # its change has to say so (Runs::ServiceApplyJob#refuse_detaching!).
    def refuse!(run)
      return unless (BY_INSTANCE + BY_CHANGE - [ "service_apply" ]).include?(run.job_type) && (name = on(run))

      detach = on_instance(run.root, name)
      raise Runs::Failure.new("refused", "#{detach.detach_first}: nothing was done") if detach
    end

    def on(run) = run.parameters["instance"] || ChangeRequest.find_by(id: run.parameters["change_request"])&.instance_name

    def lock(tenant, name) = Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "runs.detach:#{tenant}:#{name}" ]))
  end
end
