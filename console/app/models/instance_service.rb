# One instance's services as main has them (P4-INSTALL, FR-4.3, ADR 0009): its instance_<name>.services.yml, recorded by
# each plan of its project (Runs::ServicesSync), since the web app has no checkout. generated: the console's file,
# intact, so the console may change it. edited: a services file the console didn't write or that was edited since,
# which it shows but never rewrites (FR-2.4). none: no services file.
class InstanceService < ApplicationRecord
  STATES = %w[generated edited none].freeze

  validates :state, inclusion: { in: STATES }
  validates :project, inclusion: { in: ->(_) { Rails.configuration.x.console.fetch(:projects) } }
  validates :name, presence: true, uniqueness: { scope: :project }

  def self.for(instance) = find_by(project: instance.project, name: instance.name)

  def path = Generated::ServicesFile.path_for(project, name)

  def any? = services.any?

  # Whether main has a backup policy here: backup_agent in the console's own services file, as the Backups card, the
  # health rail and the backup runs all read it (an edited file's entry isn't one the console can change or rely on).
  def backup_policy? = state == "generated" && services.key?("backup_agent")

  # The environment variables its secret inputs name, which a run sets from ServiceSecret.
  def secret_names = services.values.flat_map { |inputs| inputs.values.filter_map { _1["secret"] if _1.is_a?(Hash) } }.uniq.sort
end
