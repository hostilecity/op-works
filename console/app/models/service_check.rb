# What an Ansible check found on one instance (P4-INSTALL, FR-4.2, AC-4.2): ansible-playbook --check --diff, which
# changes nothing. in_sync: no task would change. drifted: changed_tasks would. failed: the check didn't finish
# (unreachable, a task failed, or the run stopped), so it says nothing of drift.
class ServiceCheck < ApplicationRecord
  STATES = %w[in_sync drifted failed].freeze

  belongs_to :run

  validates :state, inclusion: { in: STATES }
  validates :name, presence: true

  def self.latest_for(instance) = where(project: instance.project, name: instance.name).order(checked_at: :desc, id: :desc).first

  # The latest check of each instance among these, by [project, name], in one query.
  def self.latest_by_instance(projects:, names:)
    select("DISTINCT ON (project, name) service_checks.*").where(project: projects, name: names)
      .order(:project, :name, checked_at: :desc, id: :desc).index_by { [ _1.project, _1.name ] }
  end
end
