# Move a VM into its project's tenant (ACCESS-SEGMENTS, ADR 0021 section 4; mockup instance-v2-settings.html, Move to
# tenant): a change of its project, approved like a request. Its generated file is written again with network tenant,
# or, for a hand-written file (the VMs from before the console), an override beside it sets the network card's port
# group (Generated::MoveFile), since the console never edits a hand-written file (ADR 0004). The apply changes the card
# in place, restarts the guest, waits for its tenant address and applies its new DNS record (Runs::ApplyJob).
#
# The console's own VM is refused: it runs the worker that would apply the move, and the restart would end that run
# with its state and DNS half done. It moves last, by hand, until a resumable move is decided (ADR 0021 section 4).
class MoveRequest
  include ActiveModel::Model

  # What may still hold a moved VM's old address, which the console can't change (the move's page and its run say so).
  HOLDERS = [ "fleet-cmdb's host record", "SSH known_hosts on machines that reach it by address",
              "Kamal hosts, and the GitHub variables TRUSTED_PROXIES and IMAGE_BUILD_HTTP, if they name it" ].freeze

  attr_reader :instance

  validate :movable

  def initialize(instance:)
    @instance = instance
    super()
  end

  # The VM the console itself runs on (config/console.yml console_vm), whose move is refused.
  def self.console_vm?(instance)
    vm = Rails.configuration.x.console[:console_vm].to_h.transform_keys(&:to_s)
    vm["project"] == instance.project && vm["name"] == instance.name
  end

  def tenant = (@tenant ||= Tenant.find_by(project: instance.project))

  # Already in its tenant, as main has it.
  def moved? = Tenant.placed?(instance)

  def generated_values
    return @generated_values if defined?(@generated_values)

    @generated_values = ChangeRequest.generated_values(instance)
  end

  # Why it can't move here, or nil. Shown in place of the button.
  def refusal
    return "#{instance.name} is in tenant #{instance.project}." if moved?
    return "#{instance.project} has no tenant yet: create it on the project's page, then move #{instance.name} here." unless tenant
    return "#{instance.project}'s tenant isn't ready yet (#{tenant.state.humanize(capitalize: false)}): move #{instance.name} once it is." unless tenant.ready?
    return "#{instance.name} isn't created yet: it moves once main is applied." unless instance.in_state && instance.instance_file
    if self.class.console_vm?(instance)
      return "#{instance.name} runs the console's worker, which a move would cut off mid-run: it moves last, by hand with tf-config/bin/tf (ADR 0021 section 4)."
    end
    return "#{instance.name} already has a change waiting (##{pending_change.id}): finish it first." if pending_change
    return "#{instance.project}'s tenant is full: its /28 has room for #{Tenants::VM_ADDRESSES} VMs." if tenant.full?

    nil
  end

  # Its current address, which the move replaces.
  def old_address = instance.ipv4

  # Under the request lock, checked again there, like requests and resizes.
  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      files = if generated_values
        [ { "write" => generated_values.merge("network" => Generated::InstanceFile::TENANT) } ]
      else
        [ { "move" => { "name" => instance.name } } ]
      end
      ChangeRequest.propose!(project: instance.project, title: "Move #{instance.name} into tenant #{instance.project}", files:, actor:, kind: "move",
                             audit: { "from" => old_address.to_s, "tenant" => tenant.cidr })
    end
  end

  private

  # The VM's open change, on its file or on its move's override.
  def pending_change
    return @pending_change if defined?(@pending_change)

    @pending_change = ChangeRequest.pending_for(instance) ||
                      ChangeRequest.pending.find_by(target_path: Generated::MoveFile.path_for(instance.project, instance.name))
  end

  def reset_checks
    %i[@pending_change @generated_values].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
    @tenant = nil
  end

  def movable
    reason = refusal and errors.add(:base, reason)
  end
end
