# A key that is to go from one instance (SSH-KEYS), asked for with a code. It stays until the instance was seen without the key, so one
# that was off or out of reach loses it later. note: why the last try didn't.
class SshKeyRemoval < ApplicationRecord
  belongs_to :instance

  scope :pending, -> { where(done_at: nil) }
  scope :in_tenant, ->(tenant) { joins(:instance).merge(Instance.current.where(tenant:)) }

  # The tenants with an instance that is on and still has one to lose.
  def self.owed_tenants = pending.joins(:instance).merge(Instance.current.where("power_state IS DISTINCT FROM 'off'")).distinct.pluck("instances.tenant").sort

  # The same for instances that turn out to have a key that was removed for good, with the code that was given for that.
  def self.ask_again!(instances, fingerprint:, key_name:, by:)
    asked = instances.reject { |instance| pending.exists?(instance:, fingerprint:) }.each { |instance| create!(instance:, fingerprint:, key_name:, asked_by_label: by) }
    asked.map(&:tenant).uniq.each { Runs.take_keys_off!(tenant: _1, actor: Audit::SYSTEM) }
  end

  # An instance that was just made, with a deploy key that is being removed or was, since its change was approved before that.
  def self.made_with!(instance)
    Array(instance.ssh_keys).select { _1["kind"] == "deploy" }.each do |key|
      next if SshKey.deploy.where(fingerprint: key["fingerprint"], removing_at: nil).exists?

      last = where(fingerprint: key["fingerprint"]).order(:id).last or next
      ask_again!([ instance ], fingerprint: key["fingerprint"], key_name: last.key_name, by: last.asked_by_label)
    end
  end

  # Takes a deploy key off the instances of other tenants that have it, those the page named, or SshKey::Refused.
  def self.ask!(key:, actor:, seen:)
    transaction do
      RequestLock.take
      instances = key.reload.elsewhere
      raise SshKey::Refused, "The key or the instances are others by now. Check them again" unless instances.any? && seen == key.elsewhere_as

      instances.each { |instance| pending.find_or_initialize_by(instance:, fingerprint: key.fingerprint).update!(key_name: key.name, asked_by_label: actor.email, note: nil) }
      Audit.record(actor:, action: Audit::Actions::DEPLOY_KEY_TAKEN_OFF, target: Tenant.find_by!(key: key.tenant), changes: { "fingerprint" => key.fingerprint, "instances" => instances.map(&:name) })
      instances.map(&:tenant).uniq.each { Runs.take_keys_off!(tenant: _1, actor:) }
    end
  end
end
