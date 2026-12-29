module Runs
  # Takes the keys that were asked to go (SshKeyRemoval) off a tenant's instances (SSH-KEYS; ansible/ssh_keys.yml), one after
  # another, from every file sshd reads there. As when keys are added (Runs::SshKeysJob), each instance undoes it unless the console
  # signs in anew. One that is off or fails keeps its removal, and is tried again daily and after a start.
  #
  # Never the console's own key, one that main lists, or the tenant's own deploy key: that removal is dropped, as the key belongs there.
  class SshKeysRemoveJob < RunJob
    include TerraformWork
    include SshKeysReport

    job_type "ssh_keys_remove"
    NEEDED = %w[github_app vm_access].freeze
    READS_REPORTS = true
    parameter :tenant, :tenant
    limits_concurrency to: 1, key: ->(run_id) { "ssh_keys:#{Run.find(run_id).parameters['tenant']}" }, group: "ssh_keys", duration: 4.hours

    def execute(run, log)
      tenant = run.parameters.fetch("tenant")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        console = console_public_key
        drop_kept!(tenant, workspace, console, log)
        said = SshKeyRemoval.pending.in_tenant(tenant).includes(:instance).group_by(&:instance).sort_by { |instance, _| instance.name }.map { |instance, removals| take_off(instance, removals, console, log, workspace) }
        SshKey.finish_removals!
        run.update_columns(summary: said.map(&:last).join(" ").presence || "No key was left to remove.")
        raise Runs::Failure.new("check_failed", said.reject(&:first).map(&:last).join(" ")) unless said.all?(&:first)
      end
    rescue Runs::Failure => e
      # One that never got to its instances holds nothing up: each says why, and the key leaves main all the same.
      SshKeyRemoval.pending.where(id: SshKeyRemoval.pending.in_tenant(tenant).where(note: nil).ids).update_all(note: e.message.delete_suffix(".").first(300))
      SshKey.finish_removals!
      raise
    end

    private

    def drop_kept!(tenant, workspace, console, log)
      kept = [ console, *listed_keys(workspace, tenant), deploy_key(workspace, tenant) ].compact.map { Integrations::InstanceAccess.fingerprint(_1) }
      SshKeyRemoval.pending.in_tenant(tenant).where(fingerprint: kept).each do |removal|
        log.console("#{removal.key_name} belongs on #{removal.instance.name} by now, so it stays.")
        removal.destroy!
      end
    end

    # [ whether nothing went wrong, what to say of it ].
    def take_off(instance, removals, console, log, workspace)
      name, keys, was = instance.name, removals.map(&:key_name).to_sentence, instance.tenant
      return moved(instance) unless instance.reload.tenant == was # its key may belong there by now
      return [ true, wait!(removals, OFF, "#{name} is off: #{keys} goes once it's back.") ] if instance.power_state == "off"

      gone = removals.map(&:fingerprint)
      host = ansible_host(log, workspace, instance.tenant, name)
      found = play!(name, host, log, workspace, failed: "#{name} still has #{keys}: read the log", "ssh_keys_user" => @ssh_user, "ssh_keys_wanted" => [ console_line(console) ], "ssh_keys_removed" => gone)
      changed = found["changed"]
      found = keep!(name, host, log, workspace, found["token"].to_s) if changed
      raise Runs::Failure.new("error", "#{name} still reports #{keys}") if found["keys"].any? { gone.include?(_1["fingerprint"]) }

      keys_now = named(found["keys"], console: Integrations::InstanceAccess.fingerprint(console), deploy: SshKey.deploy_of(instance.tenant))
      instance.update_columns(ssh_keys: keys_now, ssh_keys_read_at: Time.current, ssh_keys_unread: nil)
      removals.each { _1.update!(done_at: Time.current, note: nil) }
      [ true, changed ? "Removed #{keys} from #{name}." : "#{name} hasn't got #{keys}." ]
    rescue Runs::Failure => e
      log.console("#{name}: #{e.message}")
      [ false, wait!(removals, e.message.delete_suffix("."), "#{e.message.delete_suffix('.')}.") ]
    end

    # Asked again just before each: a run in its tenant looks at it anew.
    def moved(instance)
      Runs.take_keys_off!(tenant: instance.tenant, actor: Audit::SYSTEM)
      [ true, "#{instance.name} has moved to #{instance.tenant_label}: a run there goes on." ]
    end

    def wait!(removals, note, said)
      removals.each { _1.update!(note: note.first(300)) }
      said
    end
  end
end
