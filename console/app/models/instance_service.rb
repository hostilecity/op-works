# One instance's services as main has them (P4-INSTALL, FR-4.3, ADR 0009): its instance_<name>.services.yml, recorded by
# each plan of its tenant's root (Runs::ServicesSync), since the web app has no checkout. generated: the console's file,
# intact, so the console may change it. edited: a services file the console didn't write or that was edited since,
# which it shows but never rewrites (FR-2.4). none: no services file.
class InstanceService < ApplicationRecord
  STATES = %w[generated edited none].freeze

  validates :state, inclusion: { in: STATES }
  validates :tenant, inclusion: { in: ->(_) { Tenants::Roots.tenants } }
  validates :name, presence: true, uniqueness: { scope: :tenant }

  # The rows whose backups go to this folder of the bucket, by their services file: a renamed instance's (INSTANCE-RENAME).
  scope :backing_up_to, ->(folder) { where("services @> ?", { backup_agent: { folder: } }.to_json).order(:tenant, :name) }

  # The rows with a tunnel route for this public hostname.
  scope :routing, ->(hostname) { where("services @> ?", { ServiceCatalog::TUNNEL => { routes: [ { hostname: } ] } }.to_json) }

  def self.for(instance) = find_by(tenant: instance.tenant, name: instance.name)

  def path = Generated::ServicesFile.path_for(tenant, name)

  def any? = services.any?

  # Whether main has a backup policy here: backup_agent in the console's own services file, as the Backups card, the
  # health rail and the backup runs all read it (an edited file's entry isn't one the console can change or rely on).
  def backup_policy? = state == "generated" && services.key?("backup_agent")

  # Whether main has a database here and no backup policy, in the console's own services file (OVERVIEW-V2).
  def unprotected_database? = state == "generated" && services.key?("postgres") && !backup_policy?

  # The environment variables its secret inputs name, which a run sets from ServiceSecret.
  def secret_names = services.values.flat_map { |inputs| inputs.values.filter_map { _1["secret"] if _1.is_a?(Hash) } }.uniq.sort
end
