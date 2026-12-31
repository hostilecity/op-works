module Runs
  # What the propose and apply jobs share (P2-APPROVE-APPLY): their change request, a plan checked against protection,
  # and the change marked failed when the run fails before anything moved it on.
  module ChangeRequestWork
    extend ActiveSupport::Concern
    include ReachWork
    include SignInWork
    include SignInFirst
    include SeveralPlans

    included do
      parameter :root, :root # a tenant's root, or the network project for an access or tenant change
      validate_parameters do |values|
        { "change_request" => "is for another root" } unless ChangeRequest.find(values["change_request"]).root == values["root"]
      end
    end

    # The integrations' credentials, masked in the log. They run before the job's work, so a failure here (an integration
    # not set up, a box that won't open) fails the change too, as one in the work does.
    def secrets_for(run)
      change = change_request(run)
      failing_change(change, from: self.class::CHANGE_STATE) { super.merge(console_key_secrets(change)) }
    end

    private

    def change_request(run) = ChangeRequest.find(run.parameters.fetch("change_request"))

    # The plan waits for approval, with the summary the page shows, made from that same plan and stored with it
    # (ChangeRequest#waiting_on!). A summary that can't be made is none at all, never part of one: the page then shows
    # the plan's counts, with its technical details open.
    def waits_for_approval!(change, run, plan, head_sha:, base_sha:, workspace:, terraform: plan, services: nil)
      change.waiting_on!(plan_run: run, plan:, head_sha:, base_sha:, summary: change_summary(change, terraform.is_a?(ReachWork::RequestPlan) ? terraform.own : terraform, services || requested_services(change, workspace)))
    end

    MAKES_INSTANCE = %w[request rebuild].freeze

    # The Instance access key, for a change that makes or rebuilds an instance: its public half goes on it
    # (Runs::ConsoleKey). Refused without one: the console couldn't sign in to what it made.
    def console_key_secrets(change)
      return {} unless MAKES_INSTANCE.include?(change.kind)

      access = Integration.for("vm_access")
      raise Runs::Failure.new("refused", "#{Integrations::InstanceAccess.refusal(access)}: set it up in Settings, Integrations. Nothing was planned") unless access.set_up?

      @console_key = Runs::ConsoleKey.new(access.credential)
      Integrations::Checks::VmAccess.secrets(access.credential, "vm_access_key")
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "a saved credential can't be opened by this worker: test the integrations in Settings")
    end

    # An instance's deploy key goes into first boot's data as its file has it (Generated::InstanceKeyFile): one that isn't one plain public
    # key could put more there than a key, and one that nobody approved would open the instance to somebody. So nothing is made with
    # either, whatever the change is for.
    def refuse_key_files!(plans, change)
      plans.each do |root, plan|
        plan.managed_changes.each do |made|
          name = made["address"][/\Amodule\.([a-z0-9-]+)\.vsphere_virtual_machine\./, 1]
          next unless name && Array(made.dig("change", "actions")).include?("create")

          key = Generated::InstanceKeyFile.read(@root_workspaces.fetch(root).join("repo"), root, name)
          next if key.nil? || InstanceKey.approved?(key, tenant: root, name:, change:)

          raise Runs::Failure.new("refused", "#{name} would get a deploy key that nobody approved in this console. Take #{File.basename(Generated::InstanceKeyFile.path_for(root, name))} out in a pull request. Nothing was changed", plan_again: true)
        end
      end
    rescue Generated::Refused => e
      raise Runs::Failure.new("refused", "#{e.message} Nothing was changed", plan_again: true)
    end

    # Whatever the change is for, an instance its plan makes, another's that is merged but not made yet included, gets the
    # console's key or isn't made.
    def refuse_keyless!(log, plan)
      plan.managed_changes.each do |made|
        next unless made["type"] == "vsphere_virtual_machine" && Array(made.dig("change", "actions")).include?("create")
        next if console_key(log)&.given?(made)

        why = @console_key ? "its first boot doesn't get the console's SSH key" : "set up Instance access in Settings, Integrations"
        raise Runs::Failure.new("refused", "the plan would make #{made['address']}, which the console couldn't sign in to: #{why}. Nothing was changed", plan_again: true)
      end
    end

    # A first boot gives an instance every key that main lists, so none is made while one of those is nobody's (SSH-KEYS).
    def refuse_strangers_key!(change, plans)
      adds = change.files.first.to_h.dig("personal_keys", "add", "public_key") if change.kind == "ssh_key" # what its own approval names
      plans.each do |key, plan|
        made = plan.managed_changes.find { _1["type"] == "vsphere_virtual_machine" && Array(_1.dig("change", "actions")).include?("create") } or next
        lines = listed_keys(@root_workspaces.fetch(key), root_dir(@root_workspaces.fetch(key), key))
        why = stranger_among(lines.reject { adds && _1.start_with?("#{adds} ") }) or next
        raise Runs::Failure.new("refused", "the plan would make #{made['address']}, and #{why}. Nothing was changed", plan_again: true)
      end
    end

    # Which key the change's instance gets, kept with the plan that has it, for the approval and the instance's record. One
    # that isn't the approved one asks again even when git lists both, which leaves the plan the same: the page said another.
    # A plan that no longer makes it (Plan again, once it exists) says nothing: it has the key it was made with.
    def record_console_key(change, plan)
      return unless MAKES_INSTANCE.include?(change.kind) && plan.makes?(change.instance_name)

      @key_replaced = change.approved_plan_hash.present? && change.console_key.present? && change.console_key != @console_key.fingerprint
      change.update_columns(console_key: @console_key.fingerprint, ssh_keys: given_keys(change, plan))
    end

    # Every key its first boot is given, as the plan has them (SSH-KEYS).
    def given_keys(change, plan)
      made = plan.resource_changes.find { _1["address"] == "module.#{change.instance_name}.vsphere_virtual_machine.this" } or return
      own = change.instance_key || Instance.current.find_by(tenant: change.root, name: change.instance_name)&.deploy_key
      tenants = tenant_key(@root_workspaces.fetch(change.root), change.root) unless own
      change.planned_deploy_key = own&.fetch("public_key") || tenants
      InstanceKeys.of(made, console: @console_key.fingerprint, deploy: change.planned_deploy_key, tenant: (Tenants::Roots.name_of(change.root) if tenants))
    end

    # Why the merged commit's plan needs a new approval, or nil: main moved and the approval doesn't stand as it is now
    # (moved, Runs::MainMoved#still_approved?), it isn't the plan approved, or it powers off an
    # instance and the approval didn't ask for that (ChangeRequest#needs_power_off). The last looks at the plan itself, so it
    # holds whatever the fingerprint covers.
    #
    # A Delete whose volume is gone already does less than was approved, wherever main is: its approval stands.
    def unapproved(change, plan, moved)
      return if @volume_gone && nothing_else?(plan)

      why = [ moved ? "main moved after the approved plan" : (another_plan if @key_replaced || !plan.approved_as?(change.approved_plan_hash)), unasked_power_off(change, plan) ]
      why.compact.join(", and ").presence
    end

    def another_plan = @key_replaced ? "the console's SSH key was replaced after the approval" : "the merged commit's plan isn't the approved one"

    # The approval names each instance it lets the worker power off, from its plan's summary (ChangePage#power_off_names).
    # One with no summary asked about "the instance", with no name to go by: then only whether it asked counts.
    def unasked_power_off(change, plan)
      return unless plan.power_off?

      asked = change.needs_power_off ? change.plan_facts&.fetch("power_off", nil) || plan.powering_off : []
      unasked = plan.powering_off - asked
      "the plan would power off #{unasked.to_sentence}, which the approval didn't ask about" if unasked.any?
    end

    # What a file the console can't read says is nobody's bug. Anything else is, and is reported by its class and place
    # alone, since its message could quote the plan (and raised in development and tests).
    def change_summary(change, terraform, services)
      facts, wrong = made_summary(change, terraform, services)
      # Outside the rescue: an error made inside it would carry the first one along as its cause, message and all.
      Rails.error.unexpected("change ##{change.id}'s summary couldn't be made: #{wrong}", source: "runs") if wrong
      facts
    end

    # [the summary, what went wrong making it].
    def made_summary(change, terraform, services)
      [ Runs::ChangeSummary.for(change, terraform, services: services.respond_to?(:call) ? services.call : services, kept: @kept_sign_ins.to_a), nil ]
    rescue ServiceCatalog::Invalid, Runs::ChangeSummary::Unknown
      [ nil, nil ]
    rescue StandardError => e
      [ nil, "#{e.class.name} at #{e.backtrace.to_a.find { _1.include?('/app/') }.to_s[%r{/app/\S+:\d+}]}" ]
    end

    # The services a request installs, from the services file in the commit that was planned.
    def requested_services(change, workspace)
      return nil unless change.kind == "request" && change.services_file

      lambda do
        repo = workspace.join("repo")
        catalog = ServiceCatalog.new(repo)
        after = Generated::ServicesFile.read(repo.join(Generated::ServicesFile.path_for(change.root, change.instance_name)).read, catalog:)
        Runs::ChangeSummary::ServiceRules::Facts.new(before: nil, after:, catalog:, recaps: [])
      end
    end

    # The roots the change plans and applies, in order: two for a tenant's first change (ADR 0021 section 5).
    def roots_for(run) = change_request(run).planned_roots

    # Plans every root of the change from the checkout, each with its own credentials (TerraformWork), after refusing a
    # committed credential-bound value in any of them. One root's plan, or a CombinedPlan of them all, whose fingerprint
    # binds the approval to every root at once.
    #
    # With more than one root, each is planned in a workspace of its own (root_workspaces): a copy of the checkout with
    # its own home, so a saved plan, which holds that root's sensitive variables in clear, is never in the other root's
    # tree. The boundary is the environment plus separate directories: every root runs as the worker's one user, so code
    # on main, reviewed before the merge, is trusted not to read across them.
    #
    # A request's rules (Runs::ReachWork) are planned and checked on their own, and bound with the rest.
    def plan_change(log, workspace, change, lock: false)
      return plan_several(log, workspace, change, lock:) if change.puts_back_several?

      refuse_access_off_main!(change, workspace) if change.kind == "access_control" && change.merged?
      rules = reach_plan(change, log, workspace, lock:)
      plan = checked_plan(log, change, plan_roots(log, workspace, change, lock:))
      rules ? ReachWork::RequestPlan.new(rules, plan, root: change.root) : plan
    end

    # { root key => its plan }, not checked yet. Terraform can't plan a root whose import names a DNS record that is gone.
    def plan_roots(log, workspace, change, lock: false, keys: change.roots)
      # An allow list's save (ADR 0025): its plans pass the list's new addresses in place of the console's own.
      @access_list_override = change.kind == "access_list" ? { change.access_list["name"] => change.access_list["addresses"] } : {}
      @root_workspaces = root_workspaces(workspace, keys)
      roots = @root_workspaces.to_h { |key, dir| [ key, root_dir(dir, key) ] }
      roots.each { |key, root| refuse_bound_values!(@root_workspaces[key], root) }
      roots.to_h { |key, root| [ key, own_plan(log, change, key, @root_workspaces[key], root, lock:) ] }
    rescue Runs::Failure => e
      why = change.unfinished_takeover_refusal if e.reason == "exit_status"
      raise unless why

      raise Runs::Failure.new("refused", "#{why}. Nothing was changed", exit_status: e.exit_status, plan_again: true)
    end

    # Ends a merged change of Cloudflare Access that was changed back on GitHub.
    def refuse_access_off_main!(change, workspace)
      now = AccessControl.entries(change).to_h { |path, _| [ path, workspace.join("repo", path).then { Generated::AccessControlFile.read(_1.read) if _1.file? } ] }
      return unless AccessControl.off_main?(change, now)

      change.end_access_off_main!(now, actor: Audit::SYSTEM)
      raise Runs::Final.new("refused", "main no longer has it: nothing was changed")
    end

    # The hostnames that lose their sign-in here, where Cloudflare still asks for one: with an application that isn't in Terraform's
    # state, for the hostname or for all names beside it. Asked only when the plan itself deletes none.
    def note_kept_sign_ins(plans, change)
      @kept_sign_ins = []
      return unless change.kind == "access_control"

      deleted = plans.values.flat_map(&:managed_changes).select { _1.dig("change", "actions") == %w[delete] }.map { _1.dig("change", "before", "domain") }
      left = AccessControl.taken_out(change) - deleted
      return if left.empty?

      @kept_sign_ins = access_read { cloudflare_access(@root_workspaces.fetch(change.root)).asking(left) }
    end

    # A root's plan. A change of Cloudflare Access plans its own instances' modules alone (-target), as an app put online does its
    # sign-in (Runs::SignInWork): whatever else main has for the root that isn't applied, such as the route of the very hostname, waits
    # for the sign-in and never holds it up.
    def own_plan(log, change, key, workspace, root, lock:)
      return terraform_plan(log, workspace, root, lock:) unless change.kind == "access_control"

      terraform_plan(log, workspace, root, lock:, target: AccessControl.modules(change).fetch(key)).of_part
    end

    def checked_plan(log, change, plans)
      why = takeover_moved_by(plans, change) and raise Runs::Failure.new("refused", "#{why}. Nothing was changed", plan_again: true)
      plan = plans.size == 1 ? plans.values.first : Runs::CombinedPlan.new(plans)
      root = change.puts_back_several? ? plans.keys.first : change.root # each of several tenants is checked by itself
      refuse_protected!(plan, root) unless change.kind == "rename" # its own check refuses a destroy of any instance, and the new address isn't the protected one's
      refuse_console_loss!(plan, change, root)
      refuse_disk_changes!(plan, change) unless change.detach? # its own check allows one disk less, and nothing else
      refuse_unexpected_plan!(plan, change, root)
      refuse_outside_access_apps!(plans, change)
      refuse_unsigned_records!(plans, change)
      note_kept_sign_ins(plans, change)
      refuse_key_files!(plans, change)
      refuse_keyless!(log, plan)
      refuse_strangers_key!(change, plans)
      record_console_key(change, plan)
      note_closing!(change)
      plan
    end

    # Why the change can't be applied: its plan would move the DNS record of a route on main whose takeover hasn't finished
    # (TUNNEL-ROUTE-TAKEOVER), without saying that a site moves or looking whether the tunnel serves it. Nil once the record
    # is where the route needs it: then the plan leaves it alone, and this change can clear what holds the takeover up.
    # Every such takeover counts: one whose record is in place says nothing of another's.
    def takeover_moved_by(plans, change)
      change.unfinished_takeovers.select { plans.key?(_1.root) }.each do |open|
        moved = plans.fetch(open.root).managed_changes.find { |record| open.takes_over.key?(Generated::TunnelFile.hostname_at(record["address"])) } or next
        return [ change.unfinished_takeover_refusal(open), by_hand(moved) ].compact.join(". ")
      end
      nil
    end

    # What frees the root when Terraform has the record already, but not where the route needs it, or nil. The provider never
    # reads back a target that its import left empty, so pointing the record by hand doesn't help then.
    def by_hand(moved)
      return if moved.dig("change", "importing")

      host, was, target = Generated::TunnelFile.hostname_at(moved["address"]), *%w[before after].map { moved.dig("change", _1).to_h["content"] }
      return "Terraform has the record but not its target: delete the record in Cloudflare, then remove the route. #{host} is down until it has a record again" if was.blank?

      "Or set its target in Cloudflare to #{target} yourself: Terraform has the record already, so other changes can then go on"
    end

    # What main's root has left to apply, before a merge that would be held up by it.
    def main_plan(log, workspace, key)
      root = root_dir(workspace, key)
      refuse_bound_values!(workspace, root)
      terraform_plan(log, workspace, root)
    end

    # A hostname whose Access application the plan would create, when Cloudflare already has one for it, or for a path of it, that isn't
    # in the root's state, made outside op-works (ADR 0025 point 5): refused, with no import or takeover. Read with the
    # Cloudflare integration's token, from the account the roots' Access values came from.
    def refuse_outside_access_apps!(plans, change)
      return unless change.kind == "access_control" || change.signs_in?

      creating = plans.values.flat_map(&:managed_changes).filter_map do |resource|
        next unless resource["type"] == "cloudflare_zero_trust_access_application" && resource.dig("change", "actions") == %w[create]

        resource.dig("change", "after", "domain").to_s.downcase
      end.uniq
      return if creating.empty?

      own = plans.values.flat_map { |plan| plan.resources_of("cloudflare_zero_trust_access_application").values.map { _1["domain"].to_s.downcase } } - creating
      found = (access_read { @cloudflare_access.app_domains } - own).select { |domain| creating.any? { |host| Integrations::CloudflareAccess.covers?(host, domain) } }
      return if found.empty?

      raise Runs::Failure.new("refused", "Cloudflare already has an Access application for #{found.to_sentence}, made outside op-works. Remove it in Cloudflare first: nothing was changed")
    end

    # { root key => its workspace }: the run's own for one root, else workspace/roots/<key> for each, each with a copy of
    # the checkout, a home and an empty Terraform CLI configuration. A tenant change plans more than one (the system
    # roots, and since TENANT-CREATE the new tenant's own root), and so do a move, its tidy change and its revert
    # (TENANT-MOVE), whose source may be a legacy root (legacy/fleet's folder is roots/legacy_fleet).
    def root_workspaces(workspace, keys)
      return { keys.first => workspace } if keys.one?

      keys.index_with { root_workspace(workspace, _1) }
    end

    def root_workspace(workspace, key, folder: key.tr("/", "_"))
      dir = workspace.join("roots", folder)
      FileUtils.mkdir_p(dir.join("home"))
      dir.join("terraformrc").write("")
      FileUtils.cp_r(workspace.join("repo"), dir.join("repo"))
      dir
    end

    # The clone of main, with the approved commit merged into it as GitHub would, never pushed: what main will be.
    def merge_with_main!(change, log, workspace, head: change.approved_head_sha, again: "rename again")
      repo = workspace.join("repo").to_s
      remote_git(log, workspace, [ "git", "fetch", "origin", "refs/heads/#{change.branch}" ], chdir: repo)
      raise Runs::Failure.new("refused", "#{change.branch} isn't at the commit you approved any more") unless rev_parse(log, workspace, "FETCH_HEAD") == head

      merged = git(log).run([ "git", "merge", "--no-commit", "--no-ff", head ], env: committer_env(workspace), chdir: repo, allow_failure: true)
      raise Runs::Failure.new("refused", "main changed the same files since this was opened: reject it, then #{again}") unless merged.zero?
    end

    # Fails the change too, when the run fails while the change is still in from: for good on Runs::Final, so Plan again
    # isn't offered and its pull request is closed (CHANGE-PR-CLEANUP).
    def failing_change(change, from:)
      @gives_tenant_key = change.gives_tenant_key?
      yield
    rescue Runs::Parked
      raise # waiting, not failing: the change stays as it is
    rescue Runs::Failure, StandardError => e
      message = e.is_a?(Runs::Failure) ? masked(e.message) : "the worker hit an error (#{e.class.name.demodulize})"
      change.failed!(from:, message: change.reload.with_power_note(message), final: e.is_a?(Runs::Final), put_back_root: (e.put_back if e.is_a?(Runs::Failure)))
      raise
    end

    # A plan that destroys a protected instance is refused, alone or by replacing it (FR-1.2, ADR 0004).
    def refuse_protected!(plan, key)
      protected = Instance.current.where(tenant: key, protected: true, address: plan.destroying).pluck(:name)
      return if protected.empty?

      raise Runs::Failure.new("refused", "the plan would destroy #{protected.to_sentence}, which #{protected.one? ? 'is' : 'are'} protected: nothing was changed")
    end

    # A plan that destroys the console's own instance, protected or not, or powers it off, is refused, whatever it was for:
    # the worker applying it would stop midway. A volume's Grow and a rebuild check the instance they shut down themselves
    # (Runs::VolumeSequence#shut_down!); a rename's own check refuses a destroy of any instance.
    def refuse_console_loss!(plan, change, root = change.root)
      own = %w[volume_grow rebuild].include?(change.kind) ? [ change.instance_name ] : []
      gone = change.kind == "rename" ? [] : Instance.current.where(tenant: root, address: plan.destroying).select { MoveRequest.console_vm?(_1) }.map(&:name) - own
      raise Runs::Failure.new("refused", "the plan would destroy #{gone.first}, which runs this console: nothing was applied") if gone.any?

      names = plan.powering_off - own
      vm = names.find { |name| change.roots.any? { MoveRequest.console_named?(_1, name) } } or return

      raise Runs::Failure.new("refused", "the plan would power off #{vm}, which runs this console: nothing was applied")
    end

    # A plan that changes any VM's disks beyond growing one, whatever the change's kind (VM-ONE-SHAPE): a wrong disk label
    # would delete a disk, and the provider doesn't stop it (TerraformPlan#disk_refusals).
    # A volume's Delete may delete that one volume while no VM has it; an attached volume's Grow may grow it while its instance runs, as the
    # worker powers the instance off for the apply (Runs::VolumeSequence).
    def refuse_disk_changes!(plan, change = nil)
      path = change&.volume_path
      growing = change&.kind == "volume_grow" && change.attached_volume? ? [ path ] : []
      # A rebuild (VOLUME-REBUILD) may replace its own VM, with the same disks; never any other, nor any volume's file.
      rebuilding = change&.kind == "rebuild" ? change.instance_name : nil
      # One whose apply stopped after the old VM was destroyed is finished by the new VM's create, checked against the old
      # VM as the apply recorded it (rebuild_identity).
      rebuilt_from = change.rebuild_identity if rebuilding
      # Its new VM has the static MAC address its file sets (owner, 2026-12-21).
      rebuild_mac = change.files.first.to_h.dig("write", "mac_address") if rebuilding
      refusals = plan.disk_refusals(deleting: change&.kind == "volume_delete" ? [ path ] : [], growing:, rebuilding:, rebuilt_from:, rebuild_mac:)
      return if refusals.empty?

      raise Runs::Failure.new("refused", [ *refusals.first(3), "Nothing was changed.", change&.put_back_words ].compact.join(" "))
    end

    # What a change of each kind must do to its own instance, as the plan shows it (review R91-2): a request creates it,
    # a resize changes it in place (or finds it already so), a retire destroys it. A replace, which destroys the VM and
    # its disk, is never one of them. Other instances' actions come from main and are the operator's to review.
    # An Add or an Attach (VOLUME-DISKS) attaches a disk to the VM: an update in place.
    ALLOWED_ACTIONS = { "request" => %w[create], "resize" => %w[update no-op], "retire" => %w[delete], "volume_add" => %w[update], "volume_attach" => %w[update] }.freeze

    def refuse_unexpected_plan!(plan, change, root = change.root)
      refuse_unlisted_openings!(plan, change)
      return refuse_exposure_plan!(plan, change) if change.exposure
      return refuse_put_back_plan!(plan, root) if change.puts_back?
      return refuse_access_control_plan!(plan, change) if %w[access_control access_list].include?(change.kind)
      return refuse_access_plan!(plan) if change.kind == "access" # the network project has OPNsense's objects and no VMs (ADR 0016)
      return refuse_migration_plan!(plan, change) if change.kind == "access_migrate"
      return refuse_tenant_plan!(plan, change) if change.kind == "tenant"
      return refuse_move_plan!(plan, change) if change.kind == "move"
      return Runs::RailMoveCheck.new(change).check!(plan.plans) if change.moves_rail?
      return refuse_unless_empty!(plan, change) if %w[tidy revert].include?(change.kind)
      return if %w[deploy_key ssh_key].include?(change.kind) # no resource is its own: what the plan does comes from main, and the page lists it
      return if change.kind == "services" # Cloudflare Tunnel's: only its own module may change (Runs::TunnelWork#tunnel_terraform)
      return refuse_volume_plan!(plan, change) if ChangeRequest::VOLUME_CHANGE_KINDS.include?(change.kind)
      return refuse_rebuild_plan!(plan, change) if change.kind == "rebuild"
      return refuse_detach_plan!(plan, change) if change.detach?
      return refuse_rename_plan!(plan, change) if change.kind == "rename"

      address = "module.#{change.instance_name}"
      action = plan.instances.find { _1.address == address }&.planned_action
      refuse_tunnel_retire!(plan, change) if change.kind == "retire"
      return if ALLOWED_ACTIONS.fetch(change.kind).include?(action)

      raise Runs::Failure.new("refused", "the plan would #{action || 'not touch'} #{address}, which a #{change.kind} never does: nothing was changed")
    end

    # A volume's Grow changes its vsphere_virtual_disk's size in place to the size asked, and nothing else; its Delete
    # deletes it, and nothing else (ADR 0017); one a VM has is refused before this (TerraformPlan#disk_refusals). Anything else on main is the owner's to apply first. A plan that leaves the disk alone is
    # refused: for a Grow, state already records that size, though vSphere may not have it (a grow that failed on ESXi's
    # lock, VOLUMES-SPIKE quirk 1), unless vSphere has the size asked already, as an earlier run grew it; for a Delete,
    # nothing would delete it, unless it is gone already (gone_already?).
    def refuse_volume_plan!(plan, change)
      @volume_gone = false
      path = change.volume_path
      grow = change.kind == "volume_grow"
      disk = volume_disk(plan, path)
      if disk.nil? || (!grow && disk.dig("change", "actions") != %w[delete])
        done = disk.nil? && (grow ? grown_already?(change, plan) : gone_already?(change, plan))
        refuse_untouched_volume!(change, path) unless done
        @volume_gone = !grow
      end

      wrong = plan.managed_changes.filter_map do |resource|
        actions, address = resource.dig("change", "actions"), resource["address"].to_s
        next if resource.equal?(disk) && (!grow || (actions == %w[update] && resource.dig("change", "after", "size") == change.grown_to))

        "#{actions.join(' and ')} #{address}"
      end
      return if wrong.empty?

      raise Runs::Failure.new("refused", "a volume's #{grow ? 'Grow' : 'Delete'} changes only #{path}, but the plan would " \
                                         "#{wrong.first(3).to_sentence}: #{put_back_first(change)}; nothing was changed", plan_again: true, put_back: (change.root unless change.merged?))
    end

    # What to do about something else that the plan would do. Once the change is merged, main as it is has it too, and its own
    # way of doing it is this change's, so the rest is put right where it was changed (APPLY-MAIN).
    def put_back_first(change, root = change.root)
      return "put the rest right by hand first, then try again" if change.merged?

      "put #{Tenants::Roots.label(root)} back as it should be first, then try again"
    end

    # Put it back (APPLY-MAIN) applies main as it is to its whole root, so its plan is only refused what no plan may do
    # unasked. It never deletes, replaces or forgets anything, never makes an instance or a disk (one that is gone would come back
    # empty), and never touches one that is suspended, which the provider would wake. One that is off is turned on for it and
    # stopped again, as by any change (INSTANCE-POWER). The disks, the protected and the console's own instance were looked at
    # before this.
    MADE_EMPTY = %w[vsphere_virtual_machine vsphere_virtual_disk].freeze

    def refuse_put_back_plan!(plan, root)
      wrong = plan.managed_changes.filter_map do |resource|
        actions = resource.dig("change", "actions")
        "#{actions.join(' and ')} #{resource['address']}" if actions.intersect?(%w[delete forget]) || (actions.include?("create") && MADE_EMPTY.include?(resource["type"]))
      end
      what = "putting #{Tenants::Roots.label(root)} back only changes what is there"
      raise Runs::Failure.new("refused", "#{what}, but the plan would #{wrong.first(3).to_sentence}: nothing was changed") if wrong.any?

      asleep = plan.updated_while_suspended
      raise Runs::Failure.new("refused", "#{TenantDifferences.asleep_words(asleep)}, then put it back. Nothing was changed") if asleep.any?
    end

    # Nothing left to put back: somebody did, or it never was a difference.
    def as_it_should_be?(change, plan) = change.puts_back? && plan.no_changes?

    # Such a change that did some of it is done; one that did nothing ends, and the instances are read again.
    def nothing_to_put_back!(change, log)
      several = change.puts_back_several?
      Runs.refresh_plans!(roots: several ? change.put_back_tenants : [ change.root ], actor: Audit::SYSTEM)
      now = several ? "every tenant is" : "#{Tenants::Roots.label(change.root)} is"
      raise Runs::Final.new("refused", "there is nothing to put back: #{now} as it should be") unless change.applying? || change.touched_at

      change.update!(state: "applied", failure: nil)
      log.console("Nothing is left to put back: #{now} as it should be.")
    end

    # A Detach's plan (VOLUME-DELETE-ATTACHED), which is never applied while it changes anything: the VM loses this one disk,
    # and nothing else changes anywhere. It is what the approval binds to, with the VM's id and the disk's unit, which are
    # recorded when it is planned for an approval and must be the same when it is planned again after it.
    def refuse_detach_plan!(plan, change)
      if (why = plan.detach_refusal(change.instance_name, change.volume_path))
        raise Runs::Failure.new("refused", "#{why}. Finish the other change first, then try again", plan_again: true)
      end

      identity = { "vm" => plan.state_vm_id("module.#{change.instance_name}"), "unit" => plan.volume_unit(change.volume_path) }
      raise Runs::Failure.new("refused", "Terraform's state doesn't say which VM #{change.instance_name} is: refresh, then try again", plan_again: true) if identity.values.any?(&:nil?)
      return change.detach_step!(change.detach_step, **identity) if change.proposing?
      return if identity == change.detach_facts.slice("vm", "unit")

      raise Runs::Failure.new("refused", "#{change.instance_name} was made again, or its disks were moved, since this was approved: try again")
    end

    # A rebuild (ADR 0017, VOLUME-REBUILD) replaces its instance's VM, through its marker, and nothing else: its marker
    # updated, its VM replaced, its record updated to the new VM's address. Its volumes' files are left alone (the disk
    # check refuses anything else of them). Anything else on main is the owner's to apply first.
    #
    # Its own marker only being created (not in state: main's file was never applied since modules/vm took it) would
    # replace nothing, so it is refused until main is applied. Once state holds this change's own marker, an earlier apply
    # of it got that far and stopped (review of #359): Plan again then finishes it, and its plan may only create the VM,
    # when it is gone, and update its record (finishing_rebuild!).
    REBUILD_ACTIONS = { "terraform_data.rebuild" => [ %w[update] ], "vsphere_virtual_machine.this" => [ %w[delete create] ],
                        "cloudflare_record.this[0]" => [ %w[update], %w[no-op] ] }.freeze
    FINISHING_ACTIONS = { "vsphere_virtual_machine.this" => [ %w[create] ], "cloudflare_record.this[0]" => [ %w[update], %w[create], %w[no-op] ] }.freeze

    def refuse_rebuild_plan!(plan, change)
      address = "module.#{change.instance_name}"
      if plan.marker_created?(address)
        raise Runs::Failure.new("refused", "#{change.instance_name}'s rebuild marker isn't in Terraform's state yet, so this plan would replace nothing: " \
                                           "#{put_back_first(change)}; nothing was changed", plan_again: true, put_back: (change.root unless change.merged?))
      end
      return finishing_rebuild!(plan, change, address) if plan.marker_in_state(address) == change.id.to_s

      action = plan.instances.find { _1.address == address }&.planned_action
      raise Runs::Failure.new("refused", "the plan would #{action || 'not touch'} #{address}, but a rebuild replaces it: nothing was changed") unless action == "replace"

      refuse_beyond_rebuild!(plan, change, address, REBUILD_ACTIONS)
    end

    # An earlier apply of this rebuild updated its marker and stopped: the VM was replaced already (its record may be
    # left), or destroyed and not created again, or never destroyed. The last can't be finished here, since the marker no
    # longer changes: a new rebuild sets a new one. A create is allowed only for a VM that is gone, and is checked against
    # the old VM as the apply recorded it (refuse_disk_changes!, which runs first: its disks, and the MAC address its file sets).
    def finishing_rebuild!(plan, change, address)
      recorded = change.rebuild_identity.to_h
      if recorded["id"].blank?
        raise Runs::Failure.new("refused", "Terraform's state holds this rebuild's marker, but the instance it replaces wasn't recorded before the apply: read the apply's log, " \
                                           "then rebuild #{change.instance_name} again; nothing was changed")
      end
      vm = plan.vm_change(address)
      if vm.nil? && plan.state_vm_id(address) == recorded["id"]
        raise Runs::Failure.new("refused", "Terraform's state holds this rebuild's marker, but #{change.instance_name} is still the instance it was to replace: the apply stopped " \
                                           "before the replace. Rebuild it again from its Settings tab, which sets a new marker; nothing was changed")
      end

      refuse_beyond_rebuild!(plan, change, address, FINISHING_ACTIONS)
    end

    def refuse_beyond_rebuild!(plan, change, address, allowed)
      wrong = plan.managed_changes.filter_map do |resource|
        actions = resource.dig("change", "actions")
        own = resource["module_address"] == address && allowed.fetch(resource["address"].to_s.delete_prefix("#{address}."), []).include?(actions)
        "#{actions.join(' and ')} #{resource['address']}" unless own
      end
      return if wrong.empty?

      raise Runs::Failure.new("refused", "a rebuild replaces only #{change.instance_name}'s instance, but the plan would also #{wrong.first(3).to_sentence}: " \
                                         "#{put_back_first(change)}; nothing was changed", plan_again: true, put_back: (change.root unless change.merged?))
    end

    # The plan's change of the volume's own vsphere_virtual_disk, or nil.
    def volume_disk(plan, path) = plan.managed_changes.find { _1["type"] == "vsphere_virtual_disk" && Runs::TerraformPlan.volume_path((_1.dig("change", "before") || _1.dig("change", "after")).to_h["vmdk_path"]) == path }

    # A Grow whose earlier run grew the disk and stopped after (a power-on that failed): vSphere has the size asked.
    def grown_already?(change, plan) = real_volume_gb(change, vm: plan.attached_instance(change.volume_path)) == change.grown_to

    # A Delete with nothing left to delete: an earlier run deleted the file and stopped, or it was removed by hand. It takes
    # all three: the commit doesn't declare the volume, Terraform's refreshed state doesn't have it, and the datastore has no
    # such file. A file Terraform doesn't know is never deleted here: the Delete stops and says so.
    def gone_already?(change, plan)
      path = change.volume_path
      return false if change.attached_volume? || plan.attached_instance(path) || plan.volumes.any? { _1.path == path }
      return true unless volume_file?(path)

      raise Runs::Failure.new("refused", "#{path} is on the datastore, but Terraform's state doesn't have it, so this Delete can't delete it. If nothing uses it, delete it in ESXi's " \
                                         "host client, then try again. Nothing was changed", plan_again: true)
    end

    # Whether the plan does nothing beside its resources, which refuse_volume_plan! checked.
    def nothing_else?(plan) = plan.output_changes.empty? && plan.unread_changes.empty? && plan.unfinished.nil?

    def refuse_untouched_volume!(change, path)
      if change.kind == "volume_grow"
        raise Runs::Failure.new("refused", "the plan leaves #{path} alone: Terraform's state already records #{change.grown_to} GB, though vSphere may not have it " \
                                           "(a grow that failed). Grow it beyond #{change.grown_to} GB instead; nothing was changed")
      end

      raise Runs::Failure.new("refused", "the plan doesn't delete #{path}: is it in Terraform's state? Nothing was changed")
    end

    # Cloudflare Access (ADR 0025): an allow list's save may only update the list's reusable Allow policies, in place; an
    # access_control change may only change what its own instances' modules hold (module.access_control_<vm>: their
    # applications and policies, the Bypass policy among them). Anything else on main is the owner's to apply first.
    ACCESS_LIST_POLICY = /\Amodule\.access_control_[a-z0-9-]+\.cloudflare_zero_trust_access_policy\.allow\["(?<list>[a-z][a-z0-9-]*)"\]\z/

    def refuse_access_control_plan!(plan, change)
      own = AccessControl.modules(change).values.flatten.map { "#{_1}." }
      wrong = plan.managed_changes.filter_map do |resource|
        actions, address = resource.dig("change", "actions"), resource["address"].to_s
        fits = if change.kind == "access_list" then actions == [ "update" ] && ACCESS_LIST_POLICY.match(address)&.[](:list) == change.access_list["name"]
        else own.any? { address.start_with?(_1) }
        end
        [ address, "#{actions.join(' and ')} #{address}" ] unless fits
      end
      return if wrong.empty?

      root = plan.respond_to?(:plans) ? plan.plans.find { |_, one| one.managed_changes.any? { |resource| wrong.map(&:first).include?(resource["address"]) } }.first : change.root
      what = change.kind == "access_list" ? "an allow list's save only updates its Allow policies" : "this change only changes its instances' Cloudflare Access"
      raise Runs::Failure.new("refused", "#{what}, but the plan would also #{wrong.first(3).map(&:last).to_sentence}: #{put_back_first(change, root)}; nothing was changed", plan_again: true, put_back: (root unless change.merged?))
    end

    # A retire of an instance with Cloudflare Tunnel deletes its tunnel file, and one with Cloudflare Access its
    # access-control file (owner, 2026-12-17): each module may only be deleted, and only then; a retire without that file
    # never touches it.
    def refuse_tunnel_retire!(plan, change)
      deleted = { "module.tunnel_#{change.instance_name}." => change.deletes_tunnel?, "module.access_control_#{change.instance_name}." => change.deletes_access_control? }
      refuse_taken_over_retire!(plan, change)
      wrong = plan.resource_actions.select { |address, actions| (prefix = deleted.keys.find { address.start_with?(_1) }) && !(actions == %w[delete] && deleted[prefix]) }
      return if wrong.empty?

      raise Runs::Failure.new("refused", "the plan would #{wrong.first(3).map { |address, actions| "#{actions.join(' and ')} #{address}" }.to_sentence}, " \
                                         "which this retire never does: nothing was changed")
    end

    # The records its tunnel took over (TUNNEL-ROUTE-TAKEOVER), and those in another zone (TUNNEL-ZONES), go with it only while they point at it: one sent back to another
    # tunnel in Cloudflare isn't its to delete. Any other tunnel's are never a retire's.
    def refuse_taken_over_retire!(plan, change)
      main = change.deletes_tunnel? ? ServicesRequest.tunnel_on_main(change.root, change.instance_name).to_h : {}
      own = main["zones"].to_h.merge(main["takeovers"].to_h)
      tunnel = plan.resources_of("cloudflare_zero_trust_tunnel_cloudflared", side: "before")["module.tunnel_#{change.instance_name}.cloudflare_zero_trust_tunnel_cloudflared.this"].to_h["id"]
      plan.managed_changes.each do |record|
        host = Generated::TunnelFile.hostname_at(record["address"]) or next
        unless own.key?(host) && record.dig("change", "actions") == %w[delete]
          raise Runs::Failure.new("refused", "the plan would #{Array(record.dig('change', 'actions')).join(' and ')} #{record['address']}, which this retire never does: nothing was changed")
        end
        target = record.dig("change", "before").to_h["content"].presence || own.dig(host, "from") # none read back since the import
        next if tunnel.present? && target == "#{tunnel}.cfargotunnel.com"

        raise Runs::Failure.new("refused", "#{host}'s DNS record points to another tunnel now, and this retire would delete it: remove its route on #{change.instance_name}'s Tunnel tab first, which leaves the record as it is. " \
                                           "If #{change.instance_name} can't be reached, delete the record in Cloudflare and make it again with the target #{target} instead: a new one isn't Terraform's to delete. #{host} is down in between. Nothing was changed", plan_again: true)
      end
    end

    # A move's three plans (TENANT-MOVE): the move check (Runs::MoveCheck) on each root's, all imports due, as the approval
    # binds them. A resume checks each root's re-plan itself (Runs::MoveWork).
    def refuse_move_plan!(plan, change) = Runs::MoveCheck.new(change, first: true).check!(plan.plans)

    # A rename's plans (INSTANCE-RENAME): the rename check (Runs::RenameCheck) on every root's. The first one must rename
    # everything; once an apply of it was started, what is left may be less.
    def refuse_rename_plan!(plan, change) = Runs::RenameCheck.new(change, first: change.untouched?).check!(plan)

    # A move's tidy change and its revert change nothing: each root's plan must show no changes (ADR 0023 point 5).
    def refuse_unless_empty!(plan, change)
      changed = plan.plans.flat_map { |key, root| root.resource_actions.map { |address, actions| "#{actions.join(' and ')} #{address} (#{Tenants::Roots.label(key)})" } }
      return if changed.empty?

      raise Runs::Failure.new("refused", "a #{change.kind} change's plans must show no changes, but they would #{changed.first(3).to_sentence}: nothing was changed")
    end

    # An access change writes one access file, so its plan changes only access files' objects (module.access_<name>),
    # never a tenant's or anything else in the network project (review of #230): other changes there are main's, to
    # apply by hand first, and a tenant object's removal is refused outright, whatever on main asks for it.
    # A tenant's file's module is access_tenant_<name> (ACCESS-PORTS).
    ACCESS_OBJECTS = /\Amodule\.access_(?:tenant_)?[a-z0-9-]+\./

    def refuse_access_plan!(plan)
      removed = plan.removing(TENANT_OBJECTS)
      raise Runs::Failure.new("refused", "the plan would remove #{removed.first(3).to_sentence}, which an access change never does: nothing was changed") if removed.any?

      other = plan.resource_actions.keys.reject { ACCESS_OBJECTS.match?(_1) }
      return if other.empty?

      raise Runs::Failure.new("refused", "the plan also changes #{other.first(3).to_sentence}, outside the access files: put the network rules back as main has them first " \
                                         "(tf-config/bin/tf network), then try again; nothing was changed", plan_again: true)
    end

    # A migration of a tenant's VMs' access files into its own (ACCESS-PORTS, AccessMigration) moves every object the old
    # files had, keyed as before, and updates descriptions in place: its plan may only move objects and update their
    # descriptions, never create or destroy a filter, NAT rule or alias, change anything else of one, or touch any object
    # but the tenant's module's and the migrated VMs' old modules'. A move alone is no change (a no-op, left out); an
    # attribute the plan can't know yet is left out of the comparison. Anything else refuses the change before approval,
    # and the owner approves the rest like any change.
    def refuse_migration_plan!(plan, change)
      refuse_access_plan!(plan)
      own = [ "access_tenant_#{change.files.first.dig('tenant_access', 'tenant')}", *change.files.drop(1).map { File.basename(_1["delete"].to_s, ".tf") } ]
      allowed = /\Amodule\.(?:#{own.map { Regexp.escape(_1) }.join('|')})\./
      wrong = plan.managed_changes.filter_map do |c|
        actions, address = c.dig("change", "actions"), c["address"]
        next "#{actions.join(' and ')} #{address}" unless actions == [ "update" ] && allowed.match?(address)

        unknown = c.dig("change", "after_unknown").is_a?(Hash) ? c.dig("change", "after_unknown").select { |_, v| v == true }.keys : []
        before, after = [ c.dig("change", "before"), c.dig("change", "after") ].map { _1.to_h.except("description", *unknown) }
        "update #{address} beyond its description" unless before == after
      end
      return if wrong.empty?

      raise Runs::Failure.new("refused", "a migration may only move its objects and update their descriptions, but the plan would #{wrong.first(3).to_sentence}: nothing was changed")
    end

    # Public can't reach private only with the wall (RAILS-WALL) in modules/tenant: without it on main, no tenant has both.
    WALL = /^resource "opnsense_firewall_filter" "wall"/
    def refuse_unwalled!(change, workspace)
      return unless change.kind == "tenant" && change.tenant_step == "create"

      postures = change.files.first.dig("tenants", "entries").select { _1["tenant"] == change.tenant_key }.map { _1["posture"] }
      file = workspace.join("repo/tf-config/modules/tenant/main.tf")
      return if (%w[public private] - postures).any? || (file.file? && file.read.match?(WALL))

      raise Runs::Failure.new("refused", "public networks can still reach private ones, so a tenant can't have both yet. Nothing was changed")
    end

    # A port that is exposed, or closed: its opening, with the aliases of the instance and the port, and nothing else, as the
    # approval says it (Runs::ReachWork's comparison).
    def refuse_exposure_plan!(plan, change)
      raise Runs::Failure.new("refused", "#{plan.unfinished}: nothing was changed", plan_again: true) if plan.unfinished

      rules = change.exposure_rules.map { ReachWork::ReachRule.new(_1, change.exposure_state) }
      closes = change.exposure["operation"] == "remove"
      refuse_beyond_rules!(plan, change, plan.managed_changes.reject { |planned| rules.any? { closes ? _1.ends?(planned) : _1.makes?(planned) } })
      there = plan.resource_actions.keys + plan.state_resources
      raise Runs::Failure.new("refused", "the plan doesn't open the port: nothing was changed", plan_again: true) if !closes && rules.any? { there.exclude?(_1.address) }
    end

    # Whatever the change is, no port is opened between a tenant's rails but those it lists: a port it exposes, or what a rail
    # that becomes ready brings. A rename writes the instance's new name into those there are, which its own check holds it to.
    OPENING = /\.opnsense_firewall_filter\.openings\["(?<id>[^"]+)"\]\z/
    def refuse_unlisted_openings!(plan, change)
      return if change.kind == "rename"

      plans = plan.is_a?(Runs::CombinedPlan) ? plan.plans.values : [ plan ]
      wrong = plans.flat_map { |one| one.resource_actions.to_a }.select { |address, actions| (id = address[OPENING, :id]) && (actions - %w[delete forget]).any? && change.opens.exclude?(id) }
      raise Runs::Failure.new("refused", "the plan would open #{wrong.map(&:first).first(3).to_sentence}, which this change doesn't list: nothing was changed", plan_again: true) if wrong.any?
    end

    # What the change closes, and whether the key can end what is connected through it (RailClosing): asked before the approval
    # says so.
    def note_closing!(change)
      return if change.merged? # main is as it leaves it: what was found before stays

      found = RailClosing.of(change)
      found &&= found.merge("clears" => found["pairs"].any? && open_connections.allowed?)
      change.update_columns(closing: found) unless change.closing == found
    end

    def open_connections = Integrations::OpnsenseStates.new(settings: @integrations["opnsense"].settings, credential: @credentials["opnsense"], beat: -> { @run.beat! })

    # Once its rules are applied. Best effort: they are gone either way, and the change's page says when this didn't work.
    def end_connections(change, log)
      return unless change.applied? && change.closing.to_h["clears"]

      change.update_columns(closing: change.closing.merge("done" => false)) # until it did: a worker can stop here
      ended = change.closing["pairs"].sum { |pair| open_connections.end_between!(**pair.slice("address", "ports", "protocol", "from", "except").symbolize_keys) }
      change.update_columns(closing: change.closing.merge("done" => true))
      log.console("Ended #{ended} open #{'connection'.pluralize(ended)} through what was closed.") if ended.positive?
    rescue StandardError => e
      log.console("Couldn't end what was connected (#{e.class.name.demodulize}): it may stay open until it ends by itself.")
      Rails.error.report(e, handled: true, source: "runs")
    end

    # A tenant's port group (host root) and its objects in OPNsense (module.tenant) are removed only by deleting the
    # tenant, never by creating one: a plan that would delete or replace any is refused, whatever on main asks for it.
    # Change 1 also only adds: in the host root nothing but tenants' port groups, and no tenant's objects updated (one
    # that exists isn't this change's to alter). Forgetting is fine: it changes nothing in OPNsense or ESXi.
    #
    # The tenant's own root (TENANT-CREATE), in change 1 or Write its root, is generated and empty: its plan must show no
    # changes at all, and its state may hold no resource (a Plan again after its first apply finds only its data sources).
    TENANT_OBJECTS = /\A(?:vsphere_host_port_group\.tenant|module\.tenant)\[/
    PORT_GROUP = /\Avsphere_host_port_group\.tenant\[/

    def refuse_tenant_plan!(plan, change)
      return refuse_tenant_removal!(plan, change) if %w[drop remove].include?(change.tenant_step)

      removed = plan.removing(TENANT_OBJECTS)
      raise Runs::Failure.new("refused", "the plan would remove #{removed.first(3).to_sentence}, which creating a tenant never does: nothing was changed") if removed.any?
      return unless %w[create root].include?(change.tenant_step)

      plans = plan.is_a?(Runs::CombinedPlan) ? plan.plans : { change.roots.first => plan }
      refuse_tenant_root_plan!(plans, change)
      wrong = plans.flat_map do |key, root|
        root.resource_actions.filter_map do |address, actions|
          host_other = Tenants::Roots.host?(key) && !PORT_GROUP.match?(address)
          updated = TENANT_OBJECTS.match?(address) && !(actions - %w[create forget]).empty?
          "#{address} (#{key}, #{actions.join(' and ')})" if host_other || updated
        end
      end
      return if wrong.empty?

      raise Runs::Failure.new("refused", "the plan would change #{wrong.first(3).to_sentence}, which creating a tenant never does: nothing was changed")
    end

    def refuse_tenant_root_plan!(plans, change)
      root = plans[change.tenant_key] or return
      changed = root.resource_actions.map { |address, actions| "#{address} (#{actions.join(' and ')})" }
      held = change.tenant_rail ? [] : root.state_resources # a tenant that was there has its instances in it
      return if changed.empty? && held.empty?

      what = changed.any? ? "would change #{changed.first(3).to_sentence}" : "finds #{held.first(3).to_sentence} in its state"
      raise Runs::Failure.new("refused", "tenant #{change.tenant_key}'s own root must plan no changes, but its plan #{what}: nothing was changed")
    end

    # A tenant's deletion (part 5) only deletes that tenant's own objects: drop, its rules, Kea subnet and alias in
    # module.tenant["<tenant>"], or that of any rail of its (<tenant>/<posture>, ADR 0026), never its VLAN device, which the remove step takes once OPNsense has unassigned it;
    # remove, its VLAN device and its port group (vsphere_host_port_group.tenant["<tenant>"]). Each must be a delete:
    # a forget would leave the object in OPNsense or ESXi with nothing managing it, and a create or update is never a
    # deletion's (review of #232). Anything else, in either root, is refused: another tenant's objects and main's other
    # changes are never this change's to apply.
    def refuse_tenant_removal!(plan, change)
      device = /\Amodule\.tenant\["[^"]+"\]\.opnsense_interfaces_vlan\.this\z/
      plans = plan.is_a?(Runs::CombinedPlan) ? plan.plans : { change.root => plan }
      refuse_tenant_root_plan!(plans, change) if change.tenant_rail
      wrong = plans.flat_map do |key, root|
        root.resource_actions.filter_map do |address, actions|
          own = change.tenant_rail ? address[TenantRail::OBJECT, :key] == change.tenant_rail || change.rules_dropped.include?(address) : TenantRail.object_of?(change.tenant_key, address)
          allowed = own && actions == %w[delete] && !(change.tenant_step == "drop" && device.match?(address))
          "#{address} (#{key}, #{actions.join(' and ')})" unless allowed
        end
      end
      return if wrong.empty?

      raise Runs::Failure.new("refused", "the plan would change #{wrong.first(3).to_sentence}, which #{change.tenant_rail ? "dropping a rail of" : "deleting tenant"} #{change.tenant_key} never does: nothing was changed")
    end

    # A tenant's deletion's last change (step remove) deletes its root's files, so first, on main (when it's proposed, and
    # again in its apply, before the merge removes anything): no legacy root may
    # still pass the tenant its port group (a mapped ADR 0021 tenant's VMs not moved out yet, ADR 0023 point 7), and the
    # root's state must hold no resource, read under the root's lock and recorded on the tenant. Data sources (its
    # placement lookups) aren't resources: nothing in ESXi or Cloudflare is left behind by them.
    def check_tenant_removable!(change, workspace, log)
      return unless change.kind == "tenant" && change.tenant_step == "remove" && !change.tenant_rail

      tenant = Tenant.by_key(change.tenant_key) or return
      refuse_port_group_passed!(tenant, workspace)
      root = workspace.join("repo", tenant.root)
      return log.console("#{tenant.root} isn't on main: no root to check.") unless root.join("backend.tf").file?

      resources = Runs::TerraformLock.hold(tenant.key) { state_resources(log, workspace, root, prefix: tenant.state_prefix) }
      tenant.update!(root_resources: resources.size, root_checked_at: Time.current)
      if resources.any?
        raise Runs::Failure.new("refused", "tenant #{tenant.name}'s root state holds #{resources.size} #{resources.one? ? 'resource' : 'resources'} " \
                                           "(#{resources.first(3).to_sentence}): retire or move them out first; nothing was deleted")
      end
      # One that main still declares, whatever the state says: its file would be left in a folder that is no root any more.
      if (left = root.glob("volumes_*.tf").map { "#{tenant.root}/#{_1.basename}" }.sort).any?
        raise Runs::Failure.new("refused", "#{left.to_sentence} #{left.one? ? 'is' : 'are'} still on main: refresh, then delete the volumes on Disks first; nothing was deleted")
      end
      log.console("Tenant #{tenant.name}'s root state holds no resource: its files can go.")
    end

    # A rail's drop, before each of its changes is pushed and again before it is merged: nothing came onto it, or into a rule from
    # it, in a way that its mark doesn't stop (RailDrop#still_free).
    # The files of its tenant's root on main are looked at too: the console may not have read an instance yet.
    def refuse_used_rail!(change, workspace)
      return unless change.tenant_rail && %w[drop remove].include?(change.tenant_step) && (drop = RailDrop.of(change))

      why = drop.still_free || used_on_main(drop, workspace) or return
      raise Runs::Failure.new("refused", "#{why.delete_suffix('.')}: nothing was changed") if change.approved_plan_hash.nil?

      refuse_unmerged!(change, "#{why} Nothing was merged")
    end

    def used_on_main(drop, workspace)
      on, unclear = Runs::RailFiles.new(workspace.join("repo", drop.tenant.root)).on(drop.rail)
      refuse_port_group_passed!(drop.tenant, workspace) unless drop.rail.long_key?
      return if (on + unclear).empty?

      "#{drop.tenant.name}'s #{drop.rail.posture} rail can't be dropped now. On main, #{TenantRail.words((on.presence || unclear).first(3))} #{on.any? ? 'has an instance on it' : "doesn't say which rail its instance is on"}."
    end

    # A change of a tenant or a rail that points to another change by now, or that is gone (TenantChange).
    def refuse_passed_on!(change)
      raise Runs::Final.new("refused", "#{change.tenant_rail ? 'the rail' : "tenant #{change.tenant_key}"} has moved on since this was asked for, so it can't go on. Nothing was changed") if change.passed_on?
      change.rail_move_refusal&.then { raise Runs::Failure.new("refused", "#{_1.delete_suffix('.')}: nothing was changed", plan_again: true) }
      return unless %w[request move].include?(change.kind) && !change.merged? && (tenant = Tenant.by_key(change.root)) && !tenant.legacy?

      rail = tenant.rail_for(change.rail)
      raise Runs::Failure.new("refused", "the rail it goes on is being dropped: nothing was changed") if rail.nil? || rail.dropping?
      raise Runs::Failure.new("refused", "an instance just left the rail it goes on, which is free again at #{rail.held_until.utc.strftime('%H:%M')} UTC: nothing was changed", plan_again: true) if rail.held?
    end

    def refuse_port_group_passed!(tenant, workspace)
      passing = Tenant.current.where(legacy: true).order(:key).select do |legacy|
        file = workspace.join("repo", legacy.root, "providers.tf")
        file.file? && Tenants::Roots.passes_port_group?(file.read, tenant.name)
      end
      return if passing.empty?

      raise Runs::Failure.new("refused", "#{passing.map { "#{_1.root}/providers.tf" }.to_sentence} still #{passing.one? ? 'passes' : 'pass'} tenant #{tenant.name}'s port group " \
                                         "(var.tenants[\"#{tenant.name}\"]): move its instances out, then remove the lines by hand in a reviewed pull request; nothing was deleted")
    end

    # A legacy tenant's deletion (LEGACY-TENANT-DELETE), on main as the workspace has it: its folder holds no instance_,
    # import_ or removed_ file and its providers.tf passes no tenant's port group; then, holding the root's lock unless
    # the caller holds it (locked), its state holds no managed resource (terraform state pull, the state bucket's key
    # alone, never logged) and its plan, in a copy of the checkout, shows no changes with an empty prior state. What it
    # found is recorded on the tenant, for its card. Returns the plan; Runs::Failure (refused) for anything else.
    def check_root_deletion!(change, run, workspace, log, locked: false)
      tenant = Tenant.current.find_by(key: change.root, legacy: true) or raise Runs::Failure.new("refused", "#{Tenants::Roots.label(change.root)} isn't a current legacy tenant")
      root = root_dir(workspace, change.root)
      contents = root_contents(root)
      backend = backend_refusal(root, prefix: tenant.state_prefix)
      raise Runs::Failure.new("refused", "#{tenant.root}/#{backend}: fix it in a reviewed hand edit first; nothing was deleted") if backend

      dir = scratch(workspace)
      copy = root_dir(dir, change.root)
      refuse_bound_values!(dir, copy)
      # The plan first, from backend.tf (just checked), then the state, initialised again for the bucket and prefix.
      read = -> { terraform_plan(log, dir, copy, lock: true).then { |plan| [ state_resources(log, dir, copy, prefix: tenant.state_prefix), plan ] } }
      resources, plan = locked ? read.() : Runs::TerraformLock.hold(change.root, &read)
      run.update_columns(summary: plan.summary)
      tenant.update!(root_resources: resources.size, root_checked_at: Time.current, root_check_run: run, **contents)
      refuse_root_contents!(tenant, contents)
      if resources.any?
        raise Runs::Failure.new("refused", "#{tenant.label}'s state holds #{resources.size} managed #{resources.one? ? 'resource' : 'resources'} " \
                                           "(#{resources.first(3).to_sentence}): retire or move them out first; nothing was deleted")
      end
      unless plan.summary == "No changes." && plan.state_resources.empty?
        raise Runs::Failure.new("refused", "#{tenant.label}'s plan shows \"#{plan.summary}\", not \"No changes.\": fix its root by hand first; nothing was deleted")
      end
      log.console("#{tenant.label}'s state holds no managed resource and its plan shows no changes: its folder can go.")
      plan
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    # A legacy tenant's deletion merged (LEGACY-TENANT-DELETE): applied, and the tenant marked deleted and audited, in one
    # transaction, but only once revision (the merge, or main for Plan again) has no folder left. A file added on main
    # between the apply's tree check and the merge would outlive the merge (review of #250): then the change fails for
    # attention, merged, and the tenant isn't marked deleted.
    def settle_root_deletion!(change, actor, workspace, log, revision:)
      folder = Tenants::Roots.path(change.root)
      if tree_id(log, workspace, "#{revision}:#{folder}")
        raise Runs::Failure.new("refused", "#{folder} is still on main at #{revision.first(7)}: main moved under the merge, and what was added there outlived it. " \
                                           "Remove the folder by hand in a reviewed pull request, then Plan again this change; the tenant isn't marked deleted")
      end

      ChangeRequest.transaction do
        change.update!(state: "applied")
        tenant = Tenant.find_by!(key: change.root)
        tenant.legacy_deleted!(change)
        Audit.record(actor:, action: Audit::Actions::TENANT_DELETED, target: tenant, changes: { "root" => folder, "change_request" => change.id, "merge" => change.merge_sha })
      end
      log.console("#{Tenants::Roots.label(change.root)} is deleted: its folder left main with merge #{change.merge_sha.first(7)}, and nothing was applied. " \
                  "Its empty state object #{Tenants::Roots.state_prefix(change.root)}/default.tfstate stays in the bucket for you to delete by hand.")
    end

    def refuse_root_contents!(tenant, contents)
      files = contents[:root_files].grep(LegacyTenantDeletion::VM_FILES)
      raise Runs::Failure.new("refused", "#{tenant.root} still holds #{files.first(3).to_sentence} on main: retire or move its instances, and tidy their moves, first; nothing was deleted") if files.any?

      groups = contents[:root_port_groups]
      return if groups.empty?

      raise Runs::Failure.new("refused", "#{tenant.root}/providers.tf still passes tenant #{groups.to_sentence}'s port group: remove that line in a reviewed hand edit first; nothing was deleted")
    end

    # A commit reaches no remote, so it gets no token.
    def committer_env(workspace)
      base_env(workspace).merge("GIT_TERMINAL_PROMPT" => "0", "GIT_AUTHOR_NAME" => "Homelab Cloud console", "GIT_AUTHOR_EMAIL" => "console@homelab.invalid",
                                "GIT_COMMITTER_NAME" => "Homelab Cloud console", "GIT_COMMITTER_EMAIL" => "console@homelab.invalid")
    end
  end
end
