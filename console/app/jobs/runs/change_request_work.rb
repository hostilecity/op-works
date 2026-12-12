module Runs
  # What the propose and apply jobs share (P2-APPROVE-APPLY): their change request, a plan checked against protection,
  # and the change marked failed when the run fails before anything moved it on.
  module ChangeRequestWork
    extend ActiveSupport::Concern

    included do
      parameter :project, :terraform_project # a VM project, or the network project for an access change
      validate_parameters do |values|
        { "change_request" => "is for another project" } unless ChangeRequest.find(values["change_request"]).project == values["project"]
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
    def plan_change(log, workspace, change, lock: false)
      roots = change.roots.to_h { [ _1, project_root(workspace, _1) ] }
      roots.each_value { refuse_bound_values!(workspace, _1) }
      plans = roots.transform_values { terraform_plan(log, workspace, _1, lock:) }
      plan = plans.size == 1 ? plans.values.first : Runs::CombinedPlan.new(plans)
      refuse_protected!(plan, change.project)
      refuse_unexpected_plan!(plan, change)
      plan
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
    def refuse_protected!(plan, project)
      protected = Instance.current.where(project:, protected: true, address: plan.destroying).pluck(:name)
      return if protected.empty?

      raise Runs::Failure.new("refused", "the plan would destroy #{protected.to_sentence}, which #{protected.one? ? 'is' : 'are'} protected: nothing was changed")
    end

    # What a change of each kind must do to its own instance, as the plan shows it (review R91-2): a request creates it,
    # a resize changes it in place (or finds it already so), a retire destroys it. A replace, which destroys the VM and
    # its disk, is never one of them. Other instances' actions come from main and are the operator's to review.
    ALLOWED_ACTIONS = { "request" => %w[create], "resize" => %w[update no-op], "retire" => %w[delete] }.freeze

    def refuse_unexpected_plan!(plan, change)
      return if change.kind == "agent_version" # shown for review only: its apply merges and applies nothing (R106-2)
      return if change.kind == "access" # the network project has OPNsense's objects and no VMs (ADR 0016)
      return refuse_tenant_removal!(plan) if change.kind == "tenant"

      address = "module.#{File.basename(change.target_path, '.tf').delete_prefix('instance_')}"
      action = plan.instances.find { _1.address == address }&.planned_action
      return if ALLOWED_ACTIONS.fetch(change.kind).include?(action)

      raise Runs::Failure.new("refused", "the plan would #{action || 'not touch'} #{address}, which a #{change.kind} never does: nothing was changed")
    end

    # A tenant's port group (host root) and its objects in OPNsense (module.tenant) are removed only by deleting the
    # tenant, never by creating one: a plan that would delete or replace any is refused, whatever on main asks for it.
    TENANT_OBJECTS = /\A(?:vsphere_host_port_group\.tenant|module\.tenant)\[/

    def refuse_tenant_removal!(plan)
      removed = plan.removing(TENANT_OBJECTS)
      return if removed.empty?

      raise Runs::Failure.new("refused", "the plan would remove #{removed.first(3).to_sentence}, which creating a tenant never does: nothing was changed")
    end

    def committer_env(workspace)
      git_env(workspace).merge("GIT_AUTHOR_NAME" => "Homelab Cloud console", "GIT_AUTHOR_EMAIL" => "console@homelab.invalid",
                               "GIT_COMMITTER_NAME" => "Homelab Cloud console", "GIT_COMMITTER_EMAIL" => "console@homelab.invalid")
    end
  end
end
