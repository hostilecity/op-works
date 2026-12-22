# What a change request knows of an instance's rename (INSTANCE-RENAME, FR-2.3): the names before and after, its files, the
# roots it plans and those it holds, and its steps. The change is the new name's (its target is that name's file), and
# renamed_from is the old one; both are the same when only the DNS name changes.
#
# A rename's files, in one commit:
#
#   [ { "write" => values, "moved_from" => old },            instance_<new>.tf, with its moved block
#     { "delete" => old instance file },
#     { "services" => { "name" => new, "from" => old } }, { "delete" => old services file },     when it has one
#     { "tunnel" => values, "moved_from" => old }, { "delete" => old tunnel file },              the same
#     { "access_control" => values, "moved_from" => old }, { "delete" => old access-control file },
#     { "services" => { "name" => vm, "from" => vm, "tenant" => its tenant } },                   each tunnel that routes to it
#     { "tenant_access" => { "tenant" => key, "state" => ... } } ]                               each tenant whose rules name it
#
# A services file's bytes are made by the worker, from main's (Runs::RenameFiles). When only the DNS name changes, there is
# the instance file and the rules, with nothing moved or deleted.
#
# rename_facts: { "dns" => [old, new], full names; "tunnels" => [[tenant, instance]], those that route to it; "hostnames" =>
# the public hostnames they route }, and what the worker adds before the merge ("host" => its old name in the inventory).
module RenameChange
  extend ActiveSupport::Concern

  # Each step's name once done, in order.
  RENAME_STEPS = %w[renamed rules_updated hostnames_moved done].freeze

  included do
    validates :rename_step, inclusion: { in: RENAME_STEPS }, allow_nil: true
    validates :renamed_from, format: { with: Generated::InstanceFile::NAME }, if: -> { kind == "rename" }
    validates :renamed_from, absence: true, unless: -> { kind == "rename" }
  end

  class_methods do
    # The renames merged in this root whose records aren't changed yet: [[old name, new name]].
    def renaming(key)
      where(kind: "rename", root: key, rename_step: nil).where.not(merge_sha: nil).where.not(state: %w[applied superseded]).order(:id).map { [ _1.renamed_from, _1.instance_name ] }
    end

    # The open rename that writes an instance's services file: its own, or its tunnel's that routes to the one renamed.
    def pending_services_rename(tenant, name)
      written = [ { services: { name:, tenant: } } ].to_json
      pending.where(kind: "rename").where("files @> ? OR (root = ? AND renamed_from = ?)", written, tenant, name).order(:id).first
    end

    # An instance's changes of one of its files (the block gives a name's path), the renames it had since included: those
    # of the path it has now, then of each earlier name's until it was renamed from it.
    def through_renames(instance)
      names_of(instance.tenant, instance.name).map { |name, before| where(target_path: yield(name)).where(id: ...before) }.reduce(:or)
    end

    # An instance's names, newest first: [[its name, nil], [the one before, the id of the rename that ended it], ...].
    def names_of(tenant, name)
      names = [ [ name, nil ] ]
      while (rename = renamed_to(tenant, *names.last))
        names << [ rename.renamed_from, rename.id ]
      end
      names
    end

    # The rename that gave an instance of the tenant this name, once its records had it; before: only one older than that.
    def renamed_to(tenant, name, before = nil)
      found = where(kind: "rename", root: tenant, target_path: Generated::Writer.path_for(tenant, name)).where.not(rename_step: nil).where.not(renamed_from: name)
      found = found.where(id: ...before) if before
      found.order(:id).last
    end
  end

  def name_changes? = renamed_from != instance_name

  def dns_from = rename_facts.to_h["dns"].to_a.first

  def dns_to = rename_facts.to_h["dns"].to_a.last

  def dns_changes? = dns_from != dns_to

  # The tunnels that route to it, [[tenant, instance]], and the public hostnames they route.
  def rename_tunnels = rename_facts.to_h["tunnels"].to_a

  def rename_hostnames = rename_facts.to_h["hostnames"].to_a

  # Whether any tenant's access rules name it: then its files have theirs, and the network project is planned too.
  def renames_rules? = kind == "rename" && files.any? { _1.key?("tenant_access") }

  # The roots it plans and applies: its tenant's, then the network project when rules name it.
  def rename_roots = [ root, *(Tenants::Roots::NETWORK if renames_rules?) ]

  # The roots it holds from its merge until nothing of them is left to do: those, and each tunnel's that routes to it.
  def held_roots = kind == "rename" ? [ *rename_roots, *rename_tunnels.map(&:first) ].uniq : roots

  # Try again without a new approval: it stopped after the last of its plans was applied, so nothing is left to plan. Before
  # that, Plan again (ChangeRequest#plan_again?) asks for one of what is left.
  def retry_rename? = kind == "rename" && failed? && merged? && %w[rules_updated hostnames_moved].include?(rename_step)

  def retry_rename!(actor:)
    self.class.transaction do
      lock!
      next false unless retry_rename?

      update!(state: "applying", failure: nil)
      update!(apply_run: Runs.start!(job_type: "apply", parameters: { root:, change_request: id, resume: "rename" }, actor:))
      Audit.record(actor:, action: Audit::Actions::RENAME_RETRIED, target: self, changes: { "after" => rename_step })
      true
    end
  end

  # Why an unmerged rename can't be approved or merged now, or nil: RenameRequest's refusals again, and that what it writes
  # is still what a rename opened now would.
  def rename_refusal
    return nil unless kind == "rename" && !merged?

    instance = Instance.current.find_by(tenant: root, name: renamed_from) or return "#{renamed_from} is no longer in #{Tenants::Roots.label(root)}."
    form = RenameRequest.new(instance:, name: instance_name, dns_label: dns_to.to_s.split(".").first, change: self)
    return form.errors.full_messages.first unless form.valid?

    "What names #{renamed_from} changed since this was opened: reject it, then rename again." unless form.same_as?(self)
  end

  private

  RENAME_FILES = [ %w[write moved_from], %w[write], %w[delete], %w[services], %w[tunnel moved_from], %w[access_control moved_from], %w[tenant_access] ].freeze

  # The files at the top of this module, and nothing else: the instance's under its new name, the old name's gone.
  def rename_files_match
    return errors.add(:files, "aren't a rename's files") unless files.all? { RENAME_FILES.include?(_1.keys) } && files.first.key?("write")

    moved = files.filter_map { _1["moved_from"] }.uniq
    gone = files.filter_map { _1["delete"] }
    return errors.add(:files, "must move everything from #{renamed_from}, and delete its instance file") if name_changes? && !(moved == [ renamed_from ] && gone.include?(Generated::Writer.path_for(root, renamed_from)))

    errors.add(:files, "can't move or delete anything when only the DNS name changes") if !name_changes? && (moved + gone).any?
  end

  # A rename deletes the old name's own files, in its own root.
  def rename_delete_allowed(path)
    own = [ Generated::Writer, Generated::ServicesFile, Generated::TunnelFile ].map { _1.path_for(root, renamed_from) }
    own << Generated::AccessControlFile.path_for(root, renamed_from)
    errors.add(:files, "can delete only #{renamed_from}'s own files") unless own.include?(path)
  end
end
