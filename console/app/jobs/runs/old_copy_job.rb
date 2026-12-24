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
    parameter :change_request, :change_request, state: %w[applied failed superseded] # it may have moved the data and stopped after
    validate_parameters do |values|
      kept = ChangeRequest.find(values["change_request"]).data_move.to_h["kept"]
      { "change_request" => "kept no copy" } if kept.nil? || kept["removed_at"]
    end
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 9.hours

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      change = ChangeRequest.find(run.parameters.fetch("change_request"))
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        said, recap = move_play(change, log, workspace, host, "discard")
        refuse_unreached!(name)
        raise Runs::Failure.new("check_failed", "The old copy wasn't removed#{": #{said['why']}" if said['why']}.") unless recap&.finished? && said["state"] == "discarded"
      end
      change.note_data_move!(kept: change.data_move["kept"].merge("removed_at" => Time.current.iso8601))
      run.update_columns(summary: "Removed #{change.data_move.dig('kept', 'path')} from #{name}.")
      log.console(run.summary)
    end

    private

    def steps = nil
  end
end
