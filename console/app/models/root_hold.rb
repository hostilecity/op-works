# A Terraform root a merged move holds until it's done or reverted (TENANT-MOVE, ADR 0023 point 5, "Holds"): its target,
# its source and the network project. Keyed by the root's path, so a system root, which has no tenants row, is held
# like a tenant's; the unique index makes a second hold fail in the database. Taken at merge, in the merge's
# transaction, after the move's refusals are checked once more; deleted when step 5 commits, or when its Revert is
# applied. A rename (INSTANCE-RENAME) and a volume's Detach (VOLUME-DELETE-ATTACHED) hold theirs alike, from the merge until
# they are done. While a root is held no other change on it is proposed or applied, and refresh plans still run.
class RootHold < ApplicationRecord
  belongs_to :change_request

  validates :root, format: { with: Tenants::Roots::PATH }

  # The hold on any of these root keys, or nil.
  def self.on(keys) = where(root: Array(keys).map { Tenants::Roots.path(_1) }).includes(:change_request).order(:id).first

  # Holds keys for change, in the caller's transaction. Raises ActiveRecord::RecordNotUnique when another change holds
  # one of them.
  def self.take!(change, keys)
    now = Time.current
    keys.each { create!(change_request: change, root: Tenants::Roots.path(_1), held_at: now) }
  end

  def self.release!(change) = where(change_request_id: change.id).delete_all

  # The root's key, from its path.
  def key = Tenants::Roots.key_at(root)

  # Why another change on the root waits: a Detach's by what it does, a move's or a rename's by where it stands.
  def refusal = change_request.detach? ? change_request.detach_first : "#{words.upcase_first}: resume or finish it first"

  # How a refusal names it: "tenant shadetree (Legacy) is held by move #49 (web)".
  def words
    label = Tenants::Roots.system?(key) ? "the #{key} project" : "tenant #{Tenants::Roots.label(key)}"
    "#{label} is held by #{change_request.kind == 'rename' ? 'rename' : 'move'} ##{change_request_id} (#{change_request.instance_name})"
  end
end
