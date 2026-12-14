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
        removed, left = Runs::TerraformLock.hold(change.root) do
          refuse_card_moved!(change, log, workspace, root)
          remove(log, workspace, root, addresses, change.instance_name)
        end
        change.update_columns(move_target_state: left.select { _1.start_with?("module.#{change.instance_name}.") }, move_checked_at: Time.current)
        Audit.record(actor: run.starter, action: Audit::Actions::MOVE_ABANDONED, target: change, changes: { "root" => Tenants::Roots.path(change.root), "removed" => removed })
        log.console(removed.empty? ? "#{change.target_label}'s state held none of the import's addresses: nothing was removed." :
                                     "Removed #{removed.to_sentence} from #{change.target_label}'s state, and nothing else.")
        log.console("Revert is offered on the change's page.") if change.revert?
      end
    end

    private

    def roots_for(run) = [ run.root ]

    # Git's token to read main, and the state bucket's key: no provider's credential, since nothing here talks to vSphere
    # or Cloudflare.
    ABANDON_NEEDED = %w[github state_bucket].freeze

    def needed_for(_key) = ABANDON_NEEDED

    def secrets_for(run)
      @roots = roots_for(run)
      open_integrations!
      { "github_token" => @credentials["github"], "github_header" => @git_auth }.merge(Integrations::Checks::StateBucket.secrets(@credentials["state_bucket"], "state_bucket_key"))
    end

    # The card already on the target's port group (the update applied, its answer lost): removing the import would leave
    # the VM in the source's state on a port group it isn't on. Resume finishes the move instead. Judged by the target's
    # state, read with the state key alone: the VM's network_id against its own placement's lookup of the tenant's port
    # group; when either isn't there, the card can't have moved by this root's apply.
    def refuse_card_moved!(change, log, workspace, root)
      resources = pulled_state(log, workspace, root)
      vm = resources.find { _1["module"] == "module.#{change.instance_name}" && _1["type"] == "vsphere_virtual_machine" && _1["mode"] == "managed" }
      port_group = resources.find { _1["module"] == "module.placement" && _1["mode"] == "data" && _1["type"] == "vsphere_network" && _1["name"] == "tenant" }
      on = vm&.dig("instances", 0, "attributes", "network_interface", 0, "network_id")
      target = port_group&.dig("instances", 0, "attributes", "id")
      return unless on && target && on == target

      raise Runs::Failure.new("refused", "#{change.instance_name}'s card is already on tenant #{change.target_label}'s port group in its state: Abandon would strand it. " \
                                         "Resume finishes the move; nothing was removed")
    end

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

    # [removed, left]: the import's addresses the state holds go, with terraform state rm; state list before and after,
    # logged for the VM's own addresses only.
    def remove(log, workspace, root, addresses, name)
      own = ->(list) { list.select { _1.start_with?("module.#{name}.") }.join(", ").presence || "nothing of #{name}" }
      before = state_list(log, workspace, root)
      log.console("terraform state list, before: #{own.(before)}")
      removing = addresses & before
      if removing.any?
        terraform_tool(log).run([ "terraform", "state", "rm", "-lock-timeout=5m", *removing ], env: state_env(workspace), chdir: root.to_s)
      end
      after = state_list(log, workspace, root)
      log.console("terraform state list, after: #{own.(after)}")
      raise Runs::Failure.new("error", "#{(after & addresses).to_sentence} is still in the state after terraform state rm") if (after & addresses).any?

      [ removing, after ]
    end
  end
end
