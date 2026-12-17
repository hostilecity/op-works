# Check and approve on a VM's Services tab (SERVICES-CHECK-APPROVE, FR-4.2, FR-S.2; ADR 0009 amendment): a services
# change that writes nothing. Its propose run checks main's services file and ansible/ tree as they are now with Ansible
# (--check --diff, which changes nothing), its approval binds to their fingerprint (ServicesPlan) with a fresh second
# factor, and service_apply applies main only while that fingerprint holds, as any services change's apply does. For a
# first install refused because main changed after the request's approval, for a service with no settings to edit
# (Docker), and for drift. Refused when ServicesRequest refuses any change of the VM's services.
class ServicesMainCheck
  include ActiveModel::Model

  attr_reader :instance

  validate :checkable

  def initialize(instance:)
    @instance = instance
  end

  def request = @request ||= ServicesRequest.new(instance:)

  # The change, or nil with errors saying why none was opened.
  def submit!(actor:)
    RequestLock.hold(self) do
      services = request.current
      ChangeRequest.propose!(root: instance.tenant, title: "Check and approve #{instance.name}'s services in #{instance.tenant_label}".first(120), kind: "services",
                             files: [ { "services" => { "name" => instance.name, "services" => services, "main" => true } } ], actor:,
                             audit: { "services" => [ services.keys, services.keys ], "check" => "main" })
    end
  end

  private

  def reset_checks = request.send(:reset_checks)

  def checkable
    reason = request.refusal
    reason ||= "#{instance.name} has no services on main to check." if request.current.empty?
    reason ||= "Set up VM access in Settings, Integrations first." unless Integration.for("vm_access").set_up?
    errors.add(:base, reason) if reason
  end
end
