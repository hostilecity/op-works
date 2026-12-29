# What a change request knows of an instance's move between its tenant's rails (RAILS-MOVE, ADR 0026 section 9). It is one change of
# the tenant's root and the network project, under one approval of both plans. Its files, in one commit: the instance's with its new
# rail, the tenant's rules as they are once it has moved, and those of a tenant whose service it must reach from there.
#
# rail_move: { "from", "to" => postures; "address" => the one it had; "closes", "keeps", "opens" => what changes, in the words that the
# approval lists; "closing", "opening" => the rules that go and come, each as Runs::ReachWork compares it; "between" => each tenant's
# rules with only what goes taken out, { tenant => state, or nil for none }; "new_address" => the one it got; "dns_at" => when its DNS record got that }.
#
# Its steps are a move's (MoveChange#move_step): closed, carded, restarted, addressed, dns, done. What is new is opened last.
module RailMoveChange
  extend ActiveSupport::Concern

  # Each step done, and the number of the next.
  RAIL_STEPS = { nil => 1, "closed" => 2, "carded" => 3, "restarted" => 3, "addressed" => 3, "dns" => 4 }.freeze

  included do
    validates :rail_move, presence: true, if: :moves_rail?
    validates :rail_move, absence: true, unless: :moves_rail?
  end

  def moves_rail? = kind == "rail_move"

  def rail_from = rail_move["from"]

  def rail_to = rail_move["to"]

  def closing_rules = Array(rail_move.to_h["closing"])

  def opening_rules = Array(rail_move.to_h["opening"])

  # Whether something is let in to the instance itself, which waits until its old address is forgotten.
  def opens_to_it? = opening_rules.any? { _1["vm"] == instance_name }

  def note_rail_move!(**values) = update_columns(rail_move: rail_move.merge(values.stringify_keys), updated_at: Time.current)

  # Why it can't be approved or merged now, or nil: RailMoveRequest's refusals, looked at again.
  def rail_move_refusal
    return unless moves_rail? && !merged?

    instance = Instance.current.find_by(tenant: root, name: instance_name) or return "#{instance_name} is no longer in #{Tenants::Roots.label(root)}."
    form = RailMoveRequest.new(instance:, rail: rail_to, change: self)
    form.refusal || form.rail_blocked&.message
  end

  private

  def rail_move_files_match
    first, *rest = files
    named = rest.map { |file| file.dig("tenant_access", "tenant") || Generated::TenantAccessFile::PATH.match(file["delete"].to_s)&.[](:tenant) }
    return if first.keys == [ "write" ] && first.dig("write", "network") == Generated::InstanceFile::TENANT && named.all? && named.uniq.size == named.size

    errors.add(:files, "must be the instance's file, then the rules of the tenants its move changes")
  end
end
