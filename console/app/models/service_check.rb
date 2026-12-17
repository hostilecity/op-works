# What an Ansible check found on one instance (P4-INSTALL, FR-4.2, AC-4.2): ansible-playbook --check --diff, which
# changes nothing. in_sync: no task would change. drifted: changed_tasks would. failed: the check didn't finish
# (unreachable, a task failed, or the run stopped), so it says nothing of drift.
class ServiceCheck < ApplicationRecord
  STATES = %w[in_sync drifted failed].freeze

  belongs_to :run

  validates :state, inclusion: { in: STATES }
  validates :name, presence: true

  def self.latest_for(instance) = where(tenant: instance.tenant, name: instance.name).order(checked_at: :desc, id: :desc).first

  # The check queued or running for the instance (Check now, or the daily one), or nil. While it is on its way it is the
  # current state: the Services tab, its cards and the rail say Checking, not the result it is about to replace.
  def self.run_in_progress(instance)
    Run.where(job_type: "service_check", state: %w[queued running], root: instance.tenant).where("parameters->>'instance' = ?", instance.name).order(:id).last
  end

  # The latest check of each instance among these, by [tenant, name], in one query.
  def self.latest_by_instance(tenants:, names:)
    select("DISTINCT ON (tenant, name) service_checks.*").where(tenant: tenants, name: names)
      .order(:tenant, :name, checked_at: :desc, id: :desc).index_by { [ _1.tenant, _1.name ] }
  end
end
