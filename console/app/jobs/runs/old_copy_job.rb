module Runs
  # Deletes the old copy of a service's data that one move kept (MOUNT-MOVE, FR-7.3), with ansible/postgres_move.yml. Only
  # ever asked for by itself: no move does it. Until then the volume the copy is on is in use (Volume.kept_refusal).
  class OldCopyJob < RunJob
    include AnsibleWork
    include DataMove

    job_type "old_copy"
    NEEDED = %w[github_app vm_access].freeze
    READS_REPORTS = true
    parameter :tenant, :tenant
    parameter :instance, :name
    parameter :change_request, :change_request, state: %w[applied failed superseded rejected], optional: true # it may have moved the data and stopped after
    parameter :found_copy, :count, optional: true # one that no change made (FoundCopy), by its number
    validate_parameters do |values|
      next { "change_request" => "or a found copy, one of the two" } unless values["change_request"].nil? ^ values["found_copy"].nil?
      next ({ "found_copy" => "isn't on the instance" } unless found_copy(values)) if values["found_copy"]

      change = ChangeRequest.find(values["change_request"])
      kept = change.data_move.to_h["kept"]
      { "change_request" => "kept no copy" } if (kept.nil? || kept["removed_at"]) && !Runs::DataMove.left_copy?(change)
    end
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 9.hours

    def self.found_copy(values)
      instance = Instance.current.find_by(tenant: values["tenant"], name: values["instance"])
      instance && FoundCopy.on(instance).find { _1.id == values["found_copy"].to_i }
    end

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      found = run.parameters["found_copy"] && self.class.found_copy(run.parameters)
      raise Runs::Failure.new("refused", "The old copy isn't on #{name} any more.") if run.parameters["found_copy"] && found.nil?

      change = found || ChangeRequest.find(run.parameters.fetch("change_request"))
      return drop_unused(change, run, log) if DataMove.left_copy?(change)

      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        said, recap = move_play(change, log, workspace, host, "discard")
        refuse_unreached!(name)
        raise Runs::Failure.new("check_failed", "The old copy wasn't removed#{": #{said['why']}" if said['why']}.") unless recap&.finished? && said["state"] == "discarded"
      end
      found ? found.removed! : change.note_data_move!(kept: change.data_move["kept"].merge("removed_at" => Time.current.iso8601))
      run.update_columns(summary: "Removed #{change.data_move.dig('kept', 'path')} from #{name}.")
      log.console(run.summary)
    end

    private

    # The first copy of a change that ended unmerged, which nothing will use.
    def drop_unused(change, run, log)
      name = run.parameters["instance"]
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, run.root, name)
        drop_first_copy(change, log, workspace, host)
        refuse_unreached!(name)
        raise Runs::Failure.new("check_failed", "The unfinished copy wasn't removed from #{name}.") if DataMove.left_copy?(change.reload)
      end
      run.update_columns(summary: "Removed the unfinished copy from #{name}.")
      log.console(run.summary)
    end

    def steps = nil
  end
end
