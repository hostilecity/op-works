module Runs
  # Abandons a move's half-done import (TENANT-MOVE, ADR 0023 point 5, "Revert and abandon"; owner, 2026-12-13): after a
  # failed step 1 that imported part or all of the VM into the target's state while its card is still on the source's
  # port group, removes exactly the addresses in the merged import_<vm>.tf that the target's state holds, with
  # terraform state rm, under the target's lock, and nothing else. It writes state outside a reviewed plan: the one
  # exception to ADR 0001 that ADR 0023 makes, limited to those addresses, that root and that moment. A job type of its
  # own (ADR 0003), started by the owner with a second factor and the VM's name typed (MoveChange#abandon!). It logs
  # terraform state list before and after, audits the addresses, and records what's left, so Revert is offered next.
  class AbandonJob < RunJob
    include TerraformWork

    job_type "abandon"
    parameter :root, :root
    parameter :change_request, :change_request, state: %w[failed]
    validate_parameters do |values|
      change = ChangeRequest.find(values["change_request"])
      if change.kind != "move" || change.root != values["root"]
        { "change_request" => "is not a move into this root" }
      end
    end
    # The target's applies queue behind it, and it behind them.
    limits_concurrency to: 1, key: ->(run_id) { "apply:#{Tenants::Roots.path(Run.find(run_id).root)}" }, duration: 1.hour

    def execute(run, log)
      change = ChangeRequest.find(run.parameters.fetch("change_request"))
      unless change.resume? && change.move_step.nil?
        raise Runs::Failure.new("refused", "move ##{change.id} isn't stopped at step 1: only a failed step 1 is abandoned")
      end

      in_workspace(run) do |workspace|
        clone(log, workspace)
        root = root_dir(workspace, change.root)
        addresses = import_addresses(change, root)
        removed, left = Runs::TerraformLock.hold(change.root) { remove(log, workspace, root, addresses) }
        change.update_columns(move_target_state: left.select { _1.start_with?("module.#{change.instance_name}.") }, move_checked_at: Time.current)
        Audit.record(actor: run.starter, action: Audit::Actions::MOVE_ABANDONED, target: change, changes: { "root" => Tenants::Roots.path(change.root), "removed" => removed })
        log.console(removed.empty? ? "#{change.target_label}'s state held none of the import's addresses: nothing was removed." :
                                     "Removed #{removed.to_sentence} from #{change.target_label}'s state, and nothing else.")
        log.console("Revert is offered on the change's page.") if change.revert?
      end
    end

    private

    def roots_for(run) = [ run.root ]

    # The merged import file's addresses: exactly the move's two, in the generated file the move wrote, or nothing is done.
    def import_addresses(change, root)
      file = root.join("import_#{change.instance_name}.tf")
      text = file.file? && !file.symlink? ? file.read : nil
      path = Generated::MoveFiles::ImportFile.path_for(change.root, change.instance_name)
      raise Runs::Failure.new("refused", "#{path} isn't on main as the console wrote it: nothing was removed") unless Generated::Header.state(text) == :intact

      addresses = text.scan(/^\s*to\s*=\s*(\S+)\s*$/).flatten
      expected = Generated::MoveFiles.addresses(change.instance_name)
      raise Runs::Failure.new("refused", "the import file names #{addresses.to_sentence}, not the move's two addresses: nothing was removed") unless addresses.sort == expected.sort

      addresses
    end

    # [removed, left]: the import's addresses the state holds go, with terraform state rm; state list before and after.
    def remove(log, workspace, root, addresses)
      before = state_list(log, workspace, root)
      log.console("terraform state list, before: #{before.join(', ').presence || 'empty'}")
      removing = addresses & before
      if removing.any?
        terraform_tool(log).run([ "terraform", "state", "rm", "-lock-timeout=5m", *removing ], env: state_env(workspace), chdir: root.to_s)
      end
      after = state_list(log, workspace, root)
      log.console("terraform state list, after: #{after.join(', ').presence || 'empty'}")
      raise Runs::Failure.new("error", "#{(after & addresses).to_sentence} is still in the state after terraform state rm") if (after & addresses).any?

      [ removing, after ]
    end
  end
end
