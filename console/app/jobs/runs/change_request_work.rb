module Runs
  # What the propose and apply jobs share (P2-APPROVE-APPLY): their change request, a plan checked against protection,
  # and the change marked failed when the run fails before anything moved it on.
  module ChangeRequestWork
    extend ActiveSupport::Concern

    included do
      parameter :root, :root # a tenant's root, or the network project for an access or tenant change
      validate_parameters do |values|
        { "change_request" => "is for another root" } unless ChangeRequest.find(values["change_request"]).root == values["root"]
      end
    end

    # The integrations' credentials, and a requested VM's agent token (P2-REQUEST): masked in the log like them, and given
    # to Terraform as its sensitive variable only, so it reaches the VM's user data and nothing else.
    # They run before the job's work, so a failure here (an integration not set up, a box that won't open) fails the
    # change too, as one in the work does.
    def secrets_for(run)
      change = change_request(run)
      failing_change(change, from: self.class::CHANGE_STATE) do
        secrets = super
        next secrets unless change.token_variable
        # Never plan a requested VM without its token: it would be created without enrolling (review R89-1).
        raise Runs::Failure.new("refused", "the fleet-cmdb token for #{change.token_variable} isn't held any more: get a new one on the change's page") unless change.token_box

        token = begin
          change.token
        rescue CredentialBox::Unreadable, CredentialBox::NoKey
          raise Runs::Failure.new("error", "the fleet-cmdb token can't be opened by this worker: get a new one on the change's page")
        end
        @token_env = { "TF_VAR_#{change.token_variable}" => token }
        secrets.merge("fleet_token" => token)
      end
    end

    private

    def change_request(run) = ChangeRequest.find(run.parameters.fetch("change_request"))

    # The roots the change plans and applies, in order: two for a tenant's first change (ADR 0021 section 5).
    def roots_for(run) = change_request(run).roots

    # Plans every root of the change from the checkout, each with its own credentials (TerraformWork), after refusing a
    # committed credential-bound value in any of them. One root's plan, or a CombinedPlan of them all, whose fingerprint
    # binds the approval to every root at once.
    #
    # With more than one root, each is planned in a workspace of its own (root_workspaces): a copy of the checkout with
    # its own home, so a saved plan, which holds that root's sensitive variables in clear, is never in the other root's
    # tree. The boundary is the environment plus separate directories: every root runs as the worker's one user, so code
    # on main, reviewed before the merge, is trusted not to read across them.
    def plan_change(log, workspace, change, lock: false)
      @root_workspaces = root_workspaces(workspace, change.roots)
      roots = @root_workspaces.to_h { |key, dir| [ key, root_dir(dir, key) ] }
      roots.each { |key, root| refuse_bound_values!(@root_workspaces[key], root) }
      plans = roots.to_h { |key, root| [ key, terraform_plan(log, @root_workspaces[key], root, lock:) ] }
      plan = plans.size == 1 ? plans.values.first : Runs::CombinedPlan.new(plans)
      refuse_protected!(plan, change.root)
      refuse_disk_changes!(plan)
      refuse_unexpected_plan!(plan, change)
      plan
    end

    # { root key => its workspace }: the run's own for one root, else workspace/roots/<key> for each, each with a copy of
    # the checkout, a home and an empty Terraform CLI configuration. Only a tenant change plans more than one: the system
    # roots, and since TENANT-CREATE the new tenant's own root, whose name is never host or network (reserved), so a key
    # is never a legacy/ path here.
    def root_workspaces(workspace, keys)
      return { keys.first => workspace } if keys.one?

      keys.to_h do |key|
        dir = workspace.join("roots", key.tr("/", "_"))
        FileUtils.mkdir_p(dir.join("home"))
        dir.join("terraformrc").write("")
        FileUtils.cp_r(workspace.join("repo"), dir.join("repo"))
        [ key, dir ]
      end
    end

    def extra_terraform_env = @token_env || {}

    # Fails the change too, when the run fails while the change is still in from.
    def failing_change(change, from:)
      yield
    rescue Runs::Failure, StandardError => e
      change.failed!(from:, message: e.is_a?(Runs::Failure) ? e.message : "the worker hit an error (#{e.class.name.demodulize})")
      raise
    end

    # A plan that destroys a protected instance is refused, alone or by replacing it (FR-1.2, ADR 0004).
    def refuse_protected!(plan, key)
      protected = Instance.current.where(tenant: key, protected: true, address: plan.destroying).pluck(:name)
      return if protected.empty?

      raise Runs::Failure.new("refused", "the plan would destroy #{protected.to_sentence}, which #{protected.one? ? 'is' : 'are'} protected: nothing was changed")
    end

    # A plan that changes any VM's disks beyond growing one, whatever the change's kind (VM-ONE-SHAPE): a wrong disk label
    # would delete a disk, and the provider doesn't stop it (TerraformPlan#disk_refusals).
    def refuse_disk_changes!(plan)
      refusals = plan.disk_refusals
      return if refusals.empty?

      raise Runs::Failure.new("refused", "#{refusals.first(3).join(' ')} Nothing was changed.")
    end

    # What a change of each kind must do to its own instance, as the plan shows it (review R91-2): a request creates it,
    # a resize changes it in place (or finds it already so), a retire destroys it. A replace, which destroys the VM and
    # its disk, is never one of them. Other instances' actions come from main and are the operator's to review.
    ALLOWED_ACTIONS = { "request" => %w[create], "resize" => %w[update no-op], "retire" => %w[delete] }.freeze

    def refuse_unexpected_plan!(plan, change)
      return if change.kind == "agent_version" # shown for review only: its apply merges and applies nothing (R106-2)
      return refuse_access_plan!(plan) if change.kind == "access" # the network project has OPNsense's objects and no VMs (ADR 0016)
      return refuse_tenant_plan!(plan, change) if change.kind == "tenant"
      return refuse_move_plan!(plan, change) if change.kind == "move"

      address = "module.#{change.instance_name}"
      action = plan.instances.find { _1.address == address }&.planned_action
      return if ALLOWED_ACTIONS.fetch(change.kind).include?(action)

      raise Runs::Failure.new("refused", "the plan would #{action || 'not touch'} #{address}, which a #{change.kind} never does: nothing was changed")
    end

    # A move changes the VM's network card in place and nothing else of its module (review of ACCESS-SEGMENTS part 3):
    # its vsphere_virtual_machine updated, before and after differing only in network_interface's network_id, never
    # replaced (which would destroy its disk). Merged, and planned again after an apply that stopped part way, the card
    # may already have moved (no change to the VM), and its DNS record may still be to update. Anything else in the
    # module, drift included, is refused: the operator approves a move, not whatever else the module would do.
    def refuse_move_plan!(plan, change)
      address = "module.#{change.instance_name}"
      vms, others = plan.module_changes(address).partition { _1["type"] == "vsphere_virtual_machine" }
      if vms.empty?
        raise Runs::Failure.new("refused", "the plan doesn't change #{address}'s network card, which a move must: nothing was changed") unless change.merged?
      elsif vms.size == 1 && vms.first.dig("change", "actions") == %w[update]
        changed = beyond_network(vms.first)
        raise Runs::Failure.new("refused", "the plan would also change #{address}'s #{changed.first(3).to_sentence}, which a move never does: nothing was changed") if changed.any?
      else
        raise Runs::Failure.new("refused", "the plan would #{plan.instances.find { _1.address == address }&.planned_action} #{address}, which a move never does: nothing was changed")
      end
      others = others.reject { _1["type"] == "cloudflare_record" && _1.dig("change", "actions") == %w[update] } if change.merged?
      return if others.empty?

      wrong = others.map { "#{_1['address']} (#{_1.dig('change', 'actions').join(' and ')})" }
      raise Runs::Failure.new("refused", "the plan would also change #{wrong.first(3).to_sentence}, which a move never does: nothing was changed")
    end

    # The VM's attributes an update changes besides its network cards' port group. An attribute only known after the
    # apply (computed) is left out: the provider sets it, not the change.
    def beyond_network(vm)
      before, after, unknown = vm.fetch("change").values_at("before", "after", "after_unknown").map(&:to_h)
      cards = ->(list, unknowns) { Array(list).each_with_index.map { |card, i| card.to_h.except("network_id", *Array(unknowns)[i].to_h.select { _2 == true }.keys) } }
      (before.keys | after.keys).reject { unknown[_1] == true }.select do |key|
        key == "network_interface" ? cards.(before[key], unknown[key]) != cards.(after[key], unknown[key]) : before[key] != after[key]
      end
    end

    # An access change writes one access file, so its plan changes only access files' objects (module.access_<name>),
    # never a tenant's or anything else in the network project (review of #230): other changes there are main's, to
    # apply by hand first, and a tenant object's removal is refused outright, whatever on main asks for it.
    ACCESS_OBJECTS = /\Amodule\.access_[a-z0-9-]+\./

    def refuse_access_plan!(plan)
      removed = plan.removing(TENANT_OBJECTS)
      raise Runs::Failure.new("refused", "the plan would remove #{removed.first(3).to_sentence}, which an access change never does: nothing was changed") if removed.any?

      other = plan.resource_actions.keys.reject { ACCESS_OBJECTS.match?(_1) }
      return if other.empty?

      raise Runs::Failure.new("refused", "the plan also changes #{other.first(3).to_sentence}, outside the access files: apply main's network project first " \
                                         "(tf-config/bin/tf network), then Plan again; nothing was changed")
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
      held = root.state_resources
      return if changed.empty? && held.empty?

      what = changed.any? ? "would change #{changed.first(3).to_sentence}" : "finds #{held.first(3).to_sentence} in its state"
      raise Runs::Failure.new("refused", "tenant #{change.tenant_key}'s own root must plan no changes, but its plan #{what}: nothing was changed")
    end

    # A tenant's deletion (part 5) only deletes that tenant's own objects: drop, its rules, Kea subnet and alias in
    # module.tenant["<tenant>"], never its VLAN device, which the remove step takes once OPNsense has unassigned it;
    # remove, its VLAN device and its port group (vsphere_host_port_group.tenant["<tenant>"]). Each must be a delete:
    # a forget would leave the object in OPNsense or ESXi with nothing managing it, and a create or update is never a
    # deletion's (review of #232). Anything else, in either root, is refused: another tenant's objects and main's other
    # changes are never this change's to apply.
    def refuse_tenant_removal!(plan, change)
      own = /\A(?:module\.tenant|vsphere_host_port_group\.tenant)\["#{Regexp.escape(change.tenant_key)}"\]/
      device = /\Amodule\.tenant\["#{Regexp.escape(change.tenant_key)}"\]\.opnsense_interfaces_vlan\.this\z/
      plans = plan.is_a?(Runs::CombinedPlan) ? plan.plans : { change.root => plan }
      wrong = plans.flat_map do |key, root|
        root.resource_actions.filter_map do |address, actions|
          allowed = own.match?(address) && actions == %w[delete] && !(change.tenant_step == "drop" && device.match?(address))
          "#{address} (#{key}, #{actions.join(' and ')})" unless allowed
        end
      end
      return if wrong.empty?

      raise Runs::Failure.new("refused", "the plan would change #{wrong.first(3).to_sentence}, which deleting tenant #{change.tenant_key} never does: nothing was changed")
    end

    # A tenant's deletion's last change (step remove) deletes its root's files, so first, on main (when it's proposed, and
    # again in its apply, before the merge removes anything): no legacy root may
    # still pass the tenant its port group (a mapped ADR 0021 tenant's VMs not moved out yet, ADR 0023 point 7), and the
    # root's state must hold no resource, read under the root's lock and recorded on the tenant. Data sources (its
    # placement lookups) aren't resources: nothing in ESXi or Cloudflare is left behind by them.
    def check_tenant_removable!(change, workspace, log)
      return unless change.kind == "tenant" && change.tenant_step == "remove"

      tenant = Tenant.by_key(change.tenant_key) or return
      refuse_port_group_passed!(tenant, workspace)
      root = workspace.join("repo", tenant.root)
      return log.console("#{tenant.root} isn't on main: no root to check.") unless root.join("backend.tf").file?

      resources = Runs::TerraformLock.hold(tenant.key) { state_resources(log, workspace, root) }
      tenant.update!(root_resources: resources.size, root_checked_at: Time.current)
      if resources.any?
        raise Runs::Failure.new("refused", "tenant #{tenant.name}'s root state holds #{resources.size} #{resources.one? ? 'resource' : 'resources'} " \
                                           "(#{resources.first(3).to_sentence}): retire or move them out first; nothing was deleted")
      end
      log.console("Tenant #{tenant.name}'s root state holds no resource: its files can go.")
    end

    def refuse_port_group_passed!(tenant, workspace)
      passing = Tenant.current.where(legacy: true).order(:key).select do |legacy|
        file = workspace.join("repo", legacy.root, "providers.tf")
        file.file? && Tenants::Roots.passes_port_group?(file.read, tenant.name)
      end
      return if passing.empty?

      raise Runs::Failure.new("refused", "#{passing.map { "#{_1.root}/providers.tf" }.to_sentence} still #{passing.one? ? 'passes' : 'pass'} tenant #{tenant.name}'s port group " \
                                         "(var.tenants[\"#{tenant.name}\"]): move its VMs out, then remove the lines by hand in a reviewed pull request; nothing was deleted")
    end

    # The managed resources in a root's state (terraform state pull, as JSON to a file of its own, read and removed):
    # their addresses. Only the state bucket's key goes to Terraform, no provider's credential.
    def state_resources(log, workspace, root)
      env = state_env(workspace)
      tool = terraform_tool(log)
      with_plugin_cache { tool.run(%w[terraform init -input=false -no-color], env:, chdir: root.to_s) }
      out = workspace.join("state.json")
      tool.run(%w[terraform state pull], env:, chdir: root.to_s, stdout_to: out.to_s)
      text = out.read
      out.delete
      return [] if text.strip.empty?

      JSON.parse(text).fetch("resources", []).select { _1["mode"] == "managed" }.map { [ _1["module"], "#{_1['type']}.#{_1['name']}" ].compact.join(".") }.uniq
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "terraform state pull gave no JSON state")
    end

    def committer_env(workspace)
      git_env(workspace).merge("GIT_AUTHOR_NAME" => "Homelab Cloud console", "GIT_AUTHOR_EMAIL" => "console@homelab.invalid",
                               "GIT_COMMITTER_NAME" => "Homelab Cloud console", "GIT_COMMITTER_EMAIL" => "console@homelab.invalid")
    end
  end
end
