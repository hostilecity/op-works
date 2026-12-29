module Runs
  # The plans of a Put it back for several tenants (PutBackSeveralRequest), each planned and checked by itself. One that can't be, is
  # left out with the reason, and the approval is for the rest. A tenant with nothing to put back has no part in it either: so Try
  # again, after an apply that stopped partway, plans only what is left. Planned again after the approval, with a tenant more or
  # less, it is another plan, which waits for another approval.
  module SeveralPlans
    private

    def plan_several(log, workspace, change, lock:)
      left_out, as_is, plans = {}, [], {}
      @root_workspaces = root_workspaces(workspace, change.put_back_wanted)
      @root_workspaces.each do |key, dir|
        plan = plan_one(log, change, key, dir, lock:)
        plan.no_changes? ? as_is << key : plans[key] = plan
      rescue Runs::Failure => e
        raise if e.reason == "interrupted" # the worker is stopping: nothing about the tenant

        left_out[key] = why_left_out(e, key, log)
        log.console("Left out #{Tenants::Roots.label(key)}: #{left_out[key]}")
      end
      refuse_all_left_out!(change, left_out) if plans.empty? && left_out.any?

      change.put_back_found!(left_out:, as_is:)
      plans.one? ? plans.values.first : Runs::CombinedPlan.new(plans)
    end

    def plan_one(log, change, key, dir, lock:)
      why = RootHold.on([ key ])&.refusal || PutBackRequest.unapplied_words(key)
      raise Runs::Failure.new("refused", why) if why

      root = root_dir(dir, key)
      refuse_bound_values!(dir, root)
      checked_plan(log, change, { key => terraform_plan(log, dir, root, lock:) })
    end

    NOTHING_DONE = /[:;.,]?\s*(?:and )?nothing was \w+\.?\z/i

    # In one sentence: the console's own words, or what the tool's come to.
    def why_left_out(error, key, log)
      said = masked(error.message)
      return Runs::Why.whole(said.sub(NOTHING_DONE, "")) unless Runs::Why.wordless?(said)

      found = begin
        Runs::Why::Finder.new(@run, said).find(log)
      rescue StandardError => e
        Rails.error.report(e, handled: true, source: "runs")
        nil
      end
      found ? Runs::Why.new(@run, cause: found, root: key).sentence : "It couldn't be planned."
    end

    def refuse_all_left_out!(change, left_out)
      why = left_out.map { |key, said| "#{Tenants::Roots.label(key)}: #{said}" }
      raise Runs::Failure.new("refused", "#{change.touched_at ? 'None of the tenants left' : 'None of the tenants'} can be put back. #{why.join(' ')}")
    end
  end
end
