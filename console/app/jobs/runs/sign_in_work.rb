module Runs
  # An app's sign-in, in the change that puts it online (ONLINE-ONE-CHANGE, ChangeOnline), in its propose and apply runs: planned by
  # itself in the root of the app's tenant, bound by the one approval with the rest, and applied before the tunnel and the hostname, so
  # that the hostname never answers before it.
  #
  # Its plan is of the app's own access-control module alone (-target), so nothing else in that root is applied with it. Where the tunnel
  # is in the same root, that root's own plan has the sign-in too. It is taken out of what the approval binds to and is looked for in, as
  # it has its own plan; and once the sign-in is applied the root is planned again, which must be the very plan that was approved, with
  # nothing of the sign-in left in it. Nothing in git says that order: a reference from the tunnel's file to the app's would break
  # the root's every plan once Cloudflare Access is removed from the app, or the app is renamed or retired.
  module SignInWork
    private

    # The plan of the app's sign-in, checked, in a workspace of its own; nil for a change without one. It is made each time, also once
    # it was applied: then it has nothing to do, or puts back what was changed since, which is approved again.
    def sign_in_plan(change, log, workspace, lock: false)
      return unless change.signs_in?

      key = change.online["tenant"]
      @sign_in_workspace = root_workspace(workspace, key, folder: "sign_in")
      root = root_dir(@sign_in_workspace, key)
      refuse_bound_values!(@sign_in_workspace, root)
      terraform_plan(log, @sign_in_workspace, root, lock:, target: change.sign_in_module).of_part.tap do |plan|
        refuse_sign_in_plan!(plan, change)
        refuse_outside_access_apps!({ key => plan }, change)
      end
    end

    # It may add to, or put back, what the app's own module holds, and never take a thing away. And the hostname must be protected
    # once it is applied.
    def refuse_sign_in_plan!(plan, change)
      raise Runs::Failure.new("refused", "Terraform stopped before it planned the sign-in: nothing was changed", plan_again: true) if plan.stopped?

      own = "#{change.sign_in_module}."
      wrong = plan.resource_actions.reject { |address, actions| address.start_with?(own) && [ %w[create], %w[update] ].include?(actions) }
      if wrong.any?
        raise Runs::Failure.new("refused", "the plan would also #{wrong.first(3).map { |address, actions| "#{actions.join(' and ')} #{address}" }.to_sentence}, which putting an app online never does: nothing was changed", plan_again: true)
      end

      app = plan.resources_of("cloudflare_zero_trust_access_application")["#{own}cloudflare_zero_trust_access_application.host[#{change.online['hostname'].to_json}]"]
      return if app&.fetch("domain", nil) == change.online["hostname"]

      raise Runs::Failure.new("refused", "the plan doesn't put a sign-in in front of #{change.online['hostname']}: nothing was changed", plan_again: true)
    end

    # Applies it, and says so at once: nothing after it can lose that it is there.
    def set_up_sign_in!(change, sign_in, log)
      return unless sign_in

      steps.start(:update_access)
      key = change.online["tenant"]
      Runs::TerraformLock.hold(key) { terraform_apply(log, @sign_in_workspace, root_dir(@sign_in_workspace, key)) } unless sign_in.no_changes?
      change.signed_in!
      log.console("#{change.online['hostname']}'s sign-in is in place.")
    end

    # The tunnel's plan once the sign-in is applied in the same root: what is applied was planned before that. It is the approved one
    # still, or nothing more is done.
    def planned_after_sign_in(change, approved, log, workspace)
      return approved unless approved && change.signs_in? && change.online["tenant"] == change.root

      @signed_in = true
      again = on_main { tunnel_terraform(change, log, workspace, lock: true) }
      return again if again && again.fingerprint == approved.fingerprint

      raise Runs::Failure.new("refused", "#{change.instance_name}'s tunnel isn't planned as it was before the sign-in was set up: nothing more was changed")
    end

    # What the change's summary is made of: the tunnel's plan with the sign-in's, which one root's has both of.
    SummaryPlan = Data.define(:plans) do
      %i[powering_off off_already found_off].each { |name| define_method(name) { plans.values.flat_map(&name).uniq } }
    end

    def with_sign_in(change, terraform, sign_in)
      return terraform unless sign_in
      return SummaryPlan.new(plans: { change.root => @whole_root }) if change.online["tenant"] == change.root

      SummaryPlan.new(plans: { change.online["tenant"] => sign_in, change.root => terraform }.compact)
    end

    # A root's plan without the sign-in, which has its own. After that was applied, there is nothing of it left.
    def without_sign_in(plan, change)
      return plan unless change.signs_in? && change.online["tenant"] == change.root

      rest = plan.without("#{change.sign_in_module}.")
      return rest if !@signed_in || rest.resource_actions.size == plan.resource_actions.size

      raise Runs::Failure.new("refused", "#{change.online['hostname']}'s sign-in isn't all in place: the hostname wasn't added")
    end
  end
end
