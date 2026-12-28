module Runs
  class ChangeSummary
    # Put it back (APPLY-MAIN): every instance's size and DNS address in words. Anything else its plan does is listed by its
    # address, each setting before and after, as what no rule knows always is.
    module PutBackRules
      private

      # What main has that nobody changed outside: approved here too, so it is said.
      def about_put_back
        ahead = @plans.values.flat_map { |plan| plan.ahead { |change| only_kept_for?(PlanAction.new(change, root: nil)) } }
        effect("warn", "#{ahead.to_sentence} #{ahead.one? ? 'has' : 'have'} changes on main that were never applied, and #{ahead.one? ? 'gets' : 'get'} them too") if ahead.any?
      end

      def put_back?(action)
        name, thing = action.address.match(/\Amodule\.([^.\[]+)\.(vsphere_virtual_machine\.this|cloudflare_record\.this\[0\])\z/)&.captures
        return false unless name
        return follows_address?(action) || (action.create? && new_record(action)) if thing.start_with?("cloudflare_record")
        return false unless action.update?

        sizes(action, name)
        both(action, "#{name}'s name in vSphere", "name") if action.changed.any? { _1.key == "name" }
        true
      end
    end
  end
end
