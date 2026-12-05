# Retire an instance (P2-RESIZE-RETIRE, FR-2.3; mockup instance.html card F): a change that deletes its generated file,
# so applying main destroys the VM and its disk. Typing the name is checked by the controller (ConfirmsName). A
# protected instance is never retired (FR-1.2; the plan check refuses it again), and only a file the console generated
# is deleted. Its fleet-cmdb host is retired by hand until fleet-cmdb has an operator API (FLEET-API).
class RetireRequest
  include ActiveModel::Model

  attr_reader :instance

  validate :retirable

  def initialize(instance:)
    @instance = instance
    super()
  end

  # Why it can't be retired here, or nil. Shown in place of the button.
  def refusal
    return "#{instance.name} is protected: it can't be retired. Unprotect it first (an audited change)." if instance.protected
    return "#{instance.name} is no longer in git: its file was already removed." unless instance.in_git && instance.instance_file
    return "Its file is hand-written: retire it in a pull request that removes #{instance.instance_file}." unless ChangeRequest.generated_values(instance)
    return "#{instance.name} already has an open change (##{open_change.id}): approve, apply or reject it first." if open_change

    nil
  end

  def submit!(actor:)
    return nil unless valid?

    ChangeRequest.propose!(project: instance.project, title: "Retire #{instance.name} (#{instance.project})", files: [ { "delete" => instance.instance_file } ],
                           actor:, kind: "retire")
  end

  private

  def open_change
    return @open_change if defined?(@open_change)

    @open_change = ChangeRequest.where(state: ChangeRequest::OPEN, project: instance.project).order(:id).find { |change| change.paths.include?(instance.instance_file) }
  end

  def retirable
    reason = refusal and errors.add(:base, reason)
  end
end
