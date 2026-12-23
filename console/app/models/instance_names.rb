# The names instances had, through their renames (INSTANCE-RENAME): what a run or a change of an earlier name is about now, and
# which of a name's changes and runs are one instance's, as another may have taken a name since. Reads every rename once.
class InstanceNames
  # One rename that changed an instance's name in the console. at: when; id: its change's.
  Rename = Data.define(:tenant, :from, :to, :at, :id)
  # A name an instance has or had. after: the rename before which the name was another's, or nil; before: the one that ended
  # it, or nil for the name it has.
  Span = Data.define(:name, :after, :before)

  # Every one, oldest first.
  def renames
    @renames ||= ChangeRequest.where(kind: "rename").where.not(rename_step: nil).filter_map do |change|
      next unless change.name_changes?

      Rename.new(tenant: change.root, from: change.renamed_from, to: change.instance_name, at: change.renamed_at, id: change.id)
    end.sort_by(&:at)
  end

  # The name now (or at a time) of the instance that had this one at since.
  def now(tenant, name, since:, at: nil)
    renames.each { |rename| name = rename.to if rename.at > since && (at.nil? || rename.at <= at) && [ rename.tenant, rename.from ] == [ tenant, name ] }
    name
  end

  # The same for a name of any tenant, as an instance's name is one tenant's only at a time.
  def current(name, since:) = renames.reduce(name) { |found, rename| rename.at > since && rename.from == found ? rename.to : found }

  # Every name the instance that has this one now had, newest first.
  def spans(tenant, name)
    found, before = [], nil
    loop do
      ours = renames.select { |rename| rename.tenant == tenant && (before.nil? || rename.at < before.at) }
      after = ours.reverse_each.find { _1.from == name }
      found << Span.new(name:, after:, before:)
      before = ours.reverse_each.find { |rename| rename.to == name && (after.nil? || rename.at > after.at) } or return found
      name = before.from
    end
  end

  # These names, and each that an instance of one of them took later.
  def later(names) = renames.reduce(names) { |found, rename| found.include?(rename.from) ? found | [ rename.to ] : found }

  # The instance a run names, as it is now, or nil when it is gone.
  def instance_of(run)
    name = run.parameters["instance"] or return
    Instance.current.find_by(tenant: run.root, name: now(run.root, name, since: run.created_at))
  end
end
