# What the Docker tab changes on an instance (SERVICE-TABS-DOCKER, FR-6.7, FR-4.2): Docker and its containers restarted, one
# container restarted, or unused images removed. Each is confirmed in its dialog and is a run in Activity, with no change
# and no approval. stop is checked for the button, when the form is posted, and by the worker, with its run as place.
#
# Turns: these runs share the instance's Ansible key with services changes, reads, maintenance switches and reboots, so
# only one is there at a time, the earlier first. A change that makes, moves, renames, resizes, rebuilds or retires the
# instance holds no such key: a press waits, parked, while one is past its own wait (waits_for), and one that isn't yet
# waits for the press (Runs::ApplyJob#take_turn!). Both decide under the root's lock (Runs::RootTurn).
class DockerRequest
  JOBS = %w[services_restart docker_prune].freeze
  # As a reboot's press: later, nobody expects it any more.
  STANDS_FOR = 15.minutes
  TOO_LATE = "It waited too long.".freeze
  SHOWN_FOR = 10.minutes

  attr_reader :instance

  def initialize(instance:, place: nil)
    @instance = instance
    @place = place
  end

  # Why not, in a sentence, or nil.
  # prune: for removing images.
  def stop(prune: false)
    return "The instance isn't there now." unless instance
    return "Set up Instance access and GitHub in Settings, Integrations first." unless Integration.for("vm_access").set_up? && Integrations::GithubApp.integration.set_up?
    return "#{instance.name} runs this console: #{prune ? 'removing images could break its deploy' : 'a restart would stop it'}." if console?
    return "#{instance.name} has no Docker on main." unless docker?
    return "#{instance.name} is being removed." unless instance.in_git

    TOO_LATE if @place && self.class.expired?(@place)
  end

  def docker? = InstanceService.for(instance)&.services.to_h.key?("docker") || false

  def console? = MoveRequest.console_vm?(instance)

  # Whether this container may be restarted: it runs, as far as the last read knows, or the last restart that touched it may
  # have left it down, and no deploy has put a newer one in its place since.
  def restarts?(container) = container.restartable? || (!container.replaced && retries?(container.name))

  # By the last restart that may have touched the container: of it, or of all where its report names it or how it ended
  # isn't known, not one of another, nor one that changed nothing. before: a run's own place, on the worker. The instance's own script looks for a newer one again.
  def retries?(name, before: nil)
    runs = Run.where(job_type: "services_restart", root: instance.tenant, state: Run::FINISHED).where("parameters->>'instance' = ? AND coalesce(parameters->>'container', ?) = ?", instance.name, name, name)
    runs = runs.where(id: ...before.id) if before
    last = runs.order(id: :desc).limit(100).find { Runs::ServicesRestartJob.touched?(_1, name) }
    last.present? && Runs::ServicesRestartJob.left_down?(last, name)
  end

  # The change on the instance that has its turn already, or nil.
  def waits_for
    change = RebootBoard.new.change_on(instance.tenant)
    change if change && self.class.about?(change, instance)
  end

  # Both start their run, or return nil when one like it is on its way.
  def restart!(actor:, container: nil) = turn { Runs.restart_services!(tenant: instance.tenant, name: instance.name, actor:, container:) }

  def prune!(actor:) = turn { Runs.prune_docker!(tenant: instance.tenant, name: instance.name, actor:) }

  # On the worker, before anything: parks the run while such a change is at work. One the worker started itself, after a
  # move, is part of that move.
  def take_turn!(run)
    return if run.started_by_type == "system"

    change = Run.transaction do
      Runs::RootTurn.take([ instance.tenant ])
      waits_for
    end
    raise Runs::Parked, 15.seconds if change
  end

  # The first of these runs on the instance that change is about, which change's apply lets go first.
  # Put it back is about every instance in its tenant.
  def self.at_work(change)
    runs = Run.where(job_type: JOBS, state: %w[queued running], started_by_type: "operator", root: change.roots).order(:id)
    return runs.first if change.kind == "put_back"

    names = [ change.instance_name, change.try(:renamed_from) ].compact
    return nil unless RebootRequest::DOING.key?(change.kind)

    runs.where("parameters->>'instance' IN (?)", names).first
  end

  def self.about?(change, instance) = change.kind == "put_back" || (RebootRequest::DOING.key?(change.kind) && [ change.instance_name, change.try(:renamed_from) ].include?(instance.name))

  def self.expired?(run, now: Time.current) = run.started_by_type == "operator" && run.created_at < now - STANDS_FOR

  # Ends those still queued past STANDS_FOR, which a change would go on waiting for (Runs.recover_interrupted!). Returns how many.
  def self.expire!(now: Time.current)
    Run.where(job_type: JOBS, state: "queued", started_by_type: "operator", created_at: ...(now - STANDS_FOR)).order(:id).to_a.count do |run|
      run.update_columns(summary: "#{TOO_LATE} Nothing was changed.")
      run.finish!("failed", reason: "refused", actor: Audit::SYSTEM, now:, from: "queued")
    end
  end

  private

  def turn
    Run.transaction do
      Runs::RootTurn.take([ instance.tenant ])
      yield
    end
  end
end
