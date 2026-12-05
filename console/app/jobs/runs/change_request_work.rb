module Runs
  # What the propose and apply jobs share (P2-APPROVE-APPLY): their change request, a plan checked against protection,
  # and the change marked failed when the run fails before anything moved it on.
  module ChangeRequestWork
    extend ActiveSupport::Concern

    included do
      parameter :project, :project
      validate_parameters do |values|
        { "change_request" => "is for another project" } unless ChangeRequest.find(values["change_request"]).project == values["project"]
      end
    end

    private

    def change_request(run) = ChangeRequest.find(run.parameters.fetch("change_request"))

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

    def committer_env(workspace)
      git_env(workspace).merge("GIT_AUTHOR_NAME" => "Homelab Cloud console", "GIT_AUTHOR_EMAIL" => "console@homelab.invalid",
                               "GIT_COMMITTER_NAME" => "Homelab Cloud console", "GIT_COMMITTER_EMAIL" => "console@homelab.invalid")
    end
  end
end
