# An allow list's addresses (CLOUDFLARE-ACCESS-SERVICE, FR-6.9, ADR 0025 point 2; mockups services-v3-cf-access-policy.html
# and -remove.html): New list, Edit (Plan change) and the last address's removal. The addresses live only in the
# console's database, never in git.
#
# - new: a list no hostname uses yet, saved at once and audited (access_list.saved): it reaches Terraform when a policy
#   picks it.
# - save: a list in use opens a change of kind access_list with no files and no pull request. Its propose run plans,
#   from main as it is, each tenant root whose access-control files use the list, with the new addresses passed in; its
#   approval needs a second factor and binds to those plans; its apply runs them, and the list takes the new
#   addresses only once every apply succeeded. A list no hostname uses is saved at once instead.
# - empty: the last address. An empty list lets no one in, so it is offered as removing protection from the hostnames
#   that use it: one access_control change of those instances' files, with the list emptied once it is applied. The
#   controller asks for the list's name typed and a new code first.
class AccessListRequest
  include ActiveModel::Model

  OPERATIONS = %w[new save empty].freeze

  attr_reader :operation, :name, :addresses

  validate :changeable

  def initialize(operation:, name:, addresses: [])
    @operation = operation.to_s
    @name = name.to_s.strip.downcase
    @addresses = Array(addresses).map { AccessAllowList.normalize(_1) }.reject(&:empty?).uniq
  end

  def list = @list ||= AccessAllowList.find_by(name:)

  # The hostnames that use the list on main: [[path, hostname]].
  def uses = @uses ||= AccessControl.uses(name)

  # The tenant roots whose files use the list, in order.
  def roots = uses.map { AccessControl.owner(_1.first).first }.uniq

  # A change, :saved when the console saved it at once, or nil with errors saying why.
  def submit!(actor:)
    RequestLock.hold(self) do
      next save_now!(actor) if operation == "new" || uses.empty?

      replaced = unfinished_pending
      replaced&.update!(state: "superseded", failure: "Replaced by a new save of allow list #{name}.")
      ChangeRequest.propose!(root: roots.first, kind: operation == "empty" ? "access_control" : "access_list", title: title.first(120), files:, actor:,
                             audit: { "access_list" => name }).tap do |change|
        next unless replaced

        replaced.update!(superseded_by: change)
        Audit.record(actor:, action: Audit::Actions::CHANGE_SUPERSEDED, target: replaced, changes: { "superseded_by" => change.id })
      end
    end
  end

  def title = operation == "empty" ? "Remove the last address from #{name}, and protection from #{uses.size} #{'hostname'.pluralize(uses.size)}" : "Save allow list #{name}"

  def conflict_message = "Another change of allow list #{name} was opened just now: open it from Activity, or try again."

  private

  def reset_checks
    @list = nil
    @uses = nil
  end

  def save_now!(actor)
    target = list || AccessAllowList.create!(name:)
    target.save_addresses!(addresses, actor:)
    :saved
  end

  def files
    return [ { "access_list" => { "name" => name, "addresses" => addresses, "roots" => roots } } ] unless operation == "empty"

    by_file = uses.group_by(&:first)
    entries = by_file.map do |path, used|
      tenant, instance = AccessControl.owner(path)
      gone = used.map(&:last)
      { "access_control" => { "tenant" => tenant, "name" => instance, "hostnames" => AccessControl.on_main.fetch(path).reject { gone.include?(_1["hostname"]) } } }
    end
    [ *entries, { "access_list" => { "name" => name, "addresses" => [] } } ]
  end

  def changeable
    return errors.add(:base, "Unknown operation.") unless OPERATIONS.include?(operation)
    return errors.add(:base, "Name the list: lowercase letters, digits and dashes, starting with a letter.") unless AccessAllowList::NAME.match?(name)
    return errors.add(:base, "An allow list named #{name} exists already.") if operation == "new" && list
    return errors.add(:base, "There is no allow list named #{name}.") if operation != "new" && list.nil?
    open = pending
    return errors.add(:base, "Change ##{open.id} on allow list #{name} is open: approve or reject it first.") if open

    operation == "empty" ? check_empty : check_addresses
  end

  def check_addresses
    bad = addresses.reject { AccessAllowList.valid_address?(_1) }
    return errors.add(:base, "#{bad.first(3).to_sentence} #{bad.one? ? "isn't an email address" : "aren't email addresses"}.") if bad.any?
    return errors.add(:base, "Add an email address.") if addresses.empty? && operation == "new"
    return errors.add(:base, "An empty list lets no one in: remove its last address with Remove, which removes protection from the hostnames that use it.") if addresses.empty?
    return errors.add(:base, "A list holds #{AccessAllowList::MAX_ADDRESSES} addresses at most.") if addresses.size > AccessAllowList::MAX_ADDRESSES

    # While a save is unfinished, saving the old addresses again is a change too: it plans them back into every root.
    errors.add(:base, "Nothing changes: add or remove an address first.") if list && addresses.sort == list.addresses.sort && !ChangeRequest.unfinished_saves.key?(name)
  end

  def check_empty
    return errors.add(:base, "#{name} has more than one address: remove the others first.") unless list.addresses.size == 1

    paths = uses.map(&:first)
    open = ChangeRequest.pending.where(kind: AccessControl::WRITES).find { (AccessControl.entries(_1).map(&:first) & paths).any? }
    errors.add(:base, "Change ##{open.id} on #{open.online.to_h['instance'] || open.instance_name}'s Cloudflare Access is open: approve or reject it first.") if open
  end

  # This list's unfinished save while it waits again (Plan again): a new save takes its place, finishing it instead.
  def unfinished_pending = ChangeRequest.pending.find_by(target_path: "access_list/#{name}")&.then { _1.unfinished_save? ? _1 : nil }

  # The open change saving or emptying this list: not an unfinished save, which a new save replaces.
  def pending
    ChangeRequest.pending.where(target_path: "access_list/#{name}").reject(&:unfinished_save?).first ||
      ChangeRequest.pending.where(kind: "access_control").where("files @> ?::jsonb", [ { "access_list" => { "name" => name } } ].to_json).first
  end
end
