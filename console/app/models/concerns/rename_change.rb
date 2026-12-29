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
# the public hostnames they route }, and what the worker adds: "renamed_at", when its records changed, and "left"
# (#rename_left).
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

    # The names a plan of this root must not record (Runs::InstanceSync and the others), as the console and main don't agree
    # on them: both of a rename merged by hand on GitHub, which the console doesn't know of yet, seen by its new name in the
    # plan; and both of one whose records changed after the plan's run started, which may have read main from before it.
    def renames_unsettled(key, seen: [], since: nil)
      renames = where(kind: "rename", root: key)
      by_hand = renames.maybe_merged.select { |change| change.name_changes? && seen.include?(change.instance_name) && !change.name_taken_since? }
      (by_hand + (since ? renamed_after(since).where(root: key).to_a : [])).flat_map { [ _1.renamed_from, _1.instance_name ] }.uniq
    end

    # The renames the console has as unmerged whose pull request someone may have merged on GitHub: any that is open, and
    # any ended (rejected, failed, superseded) until GitHub said its pull request is closed unmerged (pull_closed!).
    def maybe_merged
      unmerged = where(kind: "rename", rename_step: nil, merge_sha: nil)
      unmerged.where(state: ChangeRequest::OPEN).or(unmerged.where.not(pr_number: nil).where("NOT jsonb_exists(rename_facts, 'pull_closed')"))
    end

    # The rename in whose way a DNS name still is, or nil: one that isn't done yet, of its old and its new one; and one
    # applied with a tunnel left, of each that tunnel may still send public traffic to. Whatever had that name would get it.
    # except: the instance that may have it, as the traffic is its own.
    def holding_dns(fqdn, except: nil)
      open = holding.where(kind: "rename").where("rename_facts->'dns' @> ?", [ fqdn ].to_json)
      left = where(kind: "rename").where("jsonb_exists(rename_facts->'left', 'tunnels') AND rename_facts->'routed_dns' @> ?", [ fqdn ].to_json)
      open.or(left).order(:id).find { |change| except.nil? || !change.renames?(except) }
    end

    def renamed_after(time) = where(kind: "rename").where("(rename_facts->>'renamed_at')::timestamptz >= ?", time)

    # The instances of a tenant whose services files a rename changed after this time: its own names, and the tunnels'.
    def services_unsettled(key, seen: [], since: nil)
      tunnels = since ? renamed_after(since).flat_map(&:rename_tunnels).filter_map { |tenant, name| name if tenant == key } : []
      renames_unsettled(key, seen:, since:) | tunnels
    end

    # What a later change did, of the applied renames that have it left. A tunnel's services were applied from main, its
    # tunnel's routes with them (tunnel: [tenant, instance]); or the instance has its hostname from a rebuild (rebuilt).
    def settle_renames!(tunnel: nil, rebuilt: nil)
      applied = where(kind: "rename", state: "applied")
      applied.where("rename_facts @> ?", { left: { tunnels: [ tunnel ] } }.to_json).find_each { _1.rename_done!(tunnels: [ tunnel ]) } if tunnel
      return unless rebuilt

      applied.where(root: rebuilt.first).where("jsonb_exists(rename_facts->'left', 'hostname') OR jsonb_exists(rename_facts, 'hosts')").find_each { |change| change.rename_done!(hostname: true) if change.instance_name == rebuilt.last }
    end

    # An instance's changes of one of its files (the block gives a name's path), under each name it had (InstanceNames).
    def through_renames(instance)
      InstanceNames.new.spans(instance.tenant, instance.name).map { |span| in_span(where(target_path: yield(span.name)), span) }.reduce(:or)
    end

    # The changes made while a name was one instance's.
    def in_span(scope, span)
      scope = scope.where(id: (span.after.id + 1)..) if span.after
      span.before ? scope.where(id: ...span.before.id) : scope
    end

    # An instance that is there now and had this name before a rename, or nil: its new name.
    def renamed_away(name)
      where(kind: "rename", renamed_from: name).where.not(rename_step: nil).order(id: :desc).find { |change| change.name_changes? && Instance.current.exists?(tenant: change.root, name: change.instance_name) }&.instance_name
    end

    # The newest change of an instance's DNS name since the request or rebuild that made it as it is, when main has it: one
    # merged, or, whatever became of it here, one whose new name main's inventory gives already (host), as when it was merged
    # by hand on GitHub. nil when there is none.
    def latest_dns_rename(tenant, name, host)
      of_file = where(root: tenant, target_path: Generated::Writer.path_for(tenant, name))
      made = of_file.where(kind: %w[request rebuild], state: "applied").maximum(:id).to_i
      of_file.where(kind: "rename", id: (made + 1)..).order(id: :desc).find { |change| change.dns_changes? && (change.merged? || change.dns_to == host) }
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

  # Whether it is past moving the instance's pinned SSH host key to its new DNS name (Runs::RenameWork), done or not.
  def host_key_settled? = %w[hostnames_moved done].include?(rename_step) || (merged? && %w[applied superseded].include?(state))

  # Why nothing may sign in to the instance meanwhile (host: the name main gives it), and what ends that.
  def host_key_refusal(host)
    name = instance_name
    return "Finish #{name}'s rename first (change ##{id}): until then the console can't tell that what answers as #{host} is #{name}" if merged? || open?

    "main calls #{name} #{host} already, but change ##{id}, which gave it that name, ended here. If its pull request was merged on GitHub, the console sees it within the hour, and you finish it then. " \
      "If not, put #{dns_from} back in #{name}'s file on GitHub"
  end

  # When the console's records had its new names.
  def renamed_at = rename_facts.to_h["renamed_at"]&.then { Time.zone.parse(_1) } || merged_at || updated_at

  # The tunnels that route to it, [[tenant, instance]], and the public hostnames they route.
  def rename_tunnels = rename_facts.to_h["tunnels"].to_a

  def rename_hostnames = rename_facts.to_h["hostnames"].to_a

  # Whether any tenant's access rules name it: then its files have theirs, and the network project is planned too.
  def renames_rules? = kind == "rename" && files.any? { _1.key?("tenant_access") }

  # The roots it plans and applies: its tenant's, then the network project when rules name it.
  def rename_roots = [ root, *(Tenants::Roots::NETWORK if renames_rules?) ]

  # The roots it holds from its merge until nothing of them is left to do: those, and each tunnel's that routes to it.
  def held_roots = kind == "rename" ? [ *rename_roots, *rename_tunnels.map(&:first) ].uniq : roots

  # What is left of it once every plan of it is applied: { "tunnels" => [[tenant, instance]], those not pointed at its new
  # DNS name yet; "hostname" => the name it still calls itself }, each only while it is. The rename is over then, whatever is left: applied, holding
  # nothing, so that a tunnel or an SSH login that stays broken never keeps another change waiting. What is left is tried
  # again by itself, with nothing to plan or approve; before that, Plan again asks for an approval of the rest.
  def rename_left = rename_facts.to_h["left"].to_h

  def left_tunnels = rename_left["tunnels"].to_a

  # The public hostnames that the tunnels left route to it.
  def left_hostnames
    rows = left_tunnels.filter_map { |tenant, name| InstanceService.find_by(tenant:, name:) }
    rows.flat_map { |row| Array(row.services.dig(ServiceCatalog::TUNNEL, "routes")).select { _1["vm"] == instance_name }.map { _1["hostname"] } }.uniq.sort.presence || rename_hostnames.presence || [ "its public hostnames" ]
  end

  def hostname_left? = rename_left.key?("hostname")

  # The name it still calls itself, when that isn't the one it has: renamed back, it is.
  def other_hostname = (rename_left["hostname"] unless rename_left["hostname"] == instance_name)

  # What is left once its plans are applied: its own, and what earlier renames of the instance had left, which only this one
  # can finish now.
  def left_of_rename(inherited = {})
    own = dns_changes? ? rename_tunnels.map { |tenant, name| [ tenant, tenant == root && name == renamed_from ? instance_name : name ] } : []
    { "tunnels" => (inherited["tunnels"].to_a | own).presence, "hostname" => inherited["hostname"] || (renamed_from if name_changes?) }.compact
  end

  def rename_left? = kind == "rename" && applied? && rename_left.any?

  # Every DNS name its tunnels left may still send traffic to: its old one, and those of the renames before it whose
  # tunnels it has left.
  def routed_dns = rename_facts.to_h["routed_dns"].to_a

  # The earlier names /etc/hosts on the server may still have, { "names" => [...], "dns" => [...] }: those of every rename
  # since its hostname was last changed, or it was rebuilt.
  def hosts_names = rename_facts.to_h["hosts"].to_h

  # What a finished change of the DNS names, or the server's own names, adds to its facts. earlier: the instance's renames
  # before it that had some of it left.
  def names_left_of_rename(earlier)
    routed = earlier.select { _1.left_tunnels.any? }.flat_map(&:routed_dns)
    names = earlier.flat_map { _1.hosts_names["names"].to_a }
    dns = earlier.flat_map { _1.hosts_names["dns"].to_a }
    { "routed_dns" => ([ *routed, dns_from ].compact.uniq - [ dns_to ]), "hosts" => { "names" => [ *names, renamed_from ].uniq - [ instance_name ], "dns" => [ *dns, dns_from ].compact.uniq - [ dns_to ] } }
  end

  # Whether another change gave the name to an instance after this one was made, and is merged: main has it from that one.
  def name_taken_since? = self.class.where(target_path:, id: (id + 1)..).where.not(merge_sha: nil).exists?

  # Whether it is this instance that it renames: by its old name until the records have the new one, as another
  # instance may have the old one from then on.
  def renames?(instance) = [ instance.tenant, instance.name ] == [ root, rename_facts.to_h.key?("renamed_at") ? instance_name : renamed_from ]

  # Whether a switch of maintenance on a tunnel's instance, for app, is about what it renames or a tunnel it updates
  # (INSTANCE-MAINTENANCE): one of the two waits for the other.
  def renames_with?(tenant, tunnel, app)
    names = rename_facts.to_h.key?("renamed_at") ? [ instance_name ] : [ renamed_from, instance_name ]
    names.include?(app) || (tenant == root && names.include?(tunnel)) || (rename_tunnels | left_tunnels).include?([ tenant, tunnel ])
  end

  # Why another instance can't have this DNS name now (holding_dns). With the renamed one gone, there is nothing to finish.
  def dns_refusal(fqdn)
    return "#{fqdn} is part of change ##{id}" unless left_tunnels.any?

    way = Instance.current.exists?(tenant: root, name: instance_name) ? "finish change ##{id} first" : "remove that route from #{left_tunnels.map(&:last).to_sentence}'s Cloudflare Tunnel first"
    "#{rename_hostnames.to_sentence.presence || 'A public hostname'} may still go to #{fqdn}: #{way}"
  end

  # Its pull request, merged by someone on GitHub and not by the console, whatever the commit and whatever became of the
  # rename here: main has it, so it goes on from there. It stops as failed and merged, whose way on is Plan again, which
  # plans main as it is and asks for an approval of that. False when it is merged already.
  def merged_on_github!(sha, why)
    self.class.transaction do
      lock!
      next false if merged?

      update!(state: "failed", merge_sha: sha, merged_at: Time.current, superseded_by: nil, ended_by_label: nil, replan_head_sha: nil,
              rename_facts: rename_facts.except("rejecting"), failure: "Pull request ##{pr_number} was merged on GitHub#{why}. Try again to finish the rename.")
      hold_if_free!
      true
    end
  end

  # Its roots, unless another change has one: then its apply takes them (Runs::RenameWork#hold_merged!).
  def hold_if_free!
    self.class.transaction(requires_new: true) { RootHold.take!(self, held_roots) } unless RootHold.on(held_roots)
  rescue ActiveRecord::RecordNotUnique
    nil
  end

  # GitHub said its pull request is closed unmerged, so main never gets it.
  def pull_closed! = with_lock { update!(rename_facts: rename_facts.merge("pull_closed" => true)) }

  # Reject asks GitHub first, which only the worker can: someone may have merged the pull request, and then main has the
  # rename. The change waits as it is, and can't be approved, until Runs::PullCloseJob has closed the pull request.
  def ask_to_reject!(actor)
    run = Runs.start!(job_type: "pull_close", parameters: { change_request: id }, actor:)
    update!(rename_facts: rename_facts.merge("rejecting" => { "run" => run.id, "by" => actor.email }))
  end

  def rejecting? = (asked = (rename_facts || detach_facts).to_h["rejecting"]).present? && Run.where(id: asked["run"], state: %w[queued running]).exists?

  # What its Reject came to: rejected, or with why not, waiting as it was.
  def rejected_by_run!(actor:, failure: nil)
    self.class.transaction do
      lock!
      asked = rename_facts.to_h["rejecting"] or next false
      rest = rename_facts.except("rejecting")
      next update!(rename_facts: rest, failure:) if failure

      update!(rename_facts: rest.merge("pull_closed" => true), state: "rejected", ended_by_label: asked["by"], failure: nil, replan_head_sha: nil)
      Audit.record(actor:, action: Audit::Actions::CHANGE_REJECTED, target: self, changes: { "pull_request" => pr_number })
      true
    end
  end

  # Whether its Terraform is all done, so there is nothing to plan again.
  def rename_applied? = kind == "rename" && RENAME_STEPS.drop(1).include?(rename_step)

  # A tunnel, or its hostname, is done. Under the row's lock: a services change of a tunnel says so too.
  def rename_done!(tunnels: [], hostname: false)
    with_lock do
      left = { "tunnels" => (left_tunnels - tunnels).presence, "hostname" => (rename_left["hostname"] unless hostname) }.compact
      facts = hostname ? rename_facts.except("hosts") : rename_facts
      next if left == rename_left && facts == rename_facts

      update!(rename_facts: facts.merge("left" => left), failure: (failure if left.any?))
    end
  end

  # Its run ended after its Terraform: with nothing left, or with why the rest didn't work.
  def end_rename!(why = nil)
    self.class.transaction do
      lock!
      next false unless applying?

      RootHold.release!(self)
      update!(state: "applied", rename_step: "done", failure: (why.to_s.first(1000).presence if rename_left.any?))
      true
    end
  end

  # Why what is left can't be tried again now, or nil.
  def rename_retry_refusal
    instance = Instance.current.find_by(tenant: root, name: instance_name) or return "#{instance_name} is no longer in #{Tenants::Roots.label(root)}."
    held = self.class.hold_refusal(left_tunnels.map(&:first), except: id) and return held
    services = left_tunnels.map { |tenant, name| Generated::ServicesFile.path_for(tenant, name) }
    open = self.class.pending_for(instance) || self.class.pending.where(target_path: services).order(:id).first
    return "Change ##{open.id} is open: finish it first." if open

    RebuildRequest.rebuild_refusal(instance) # a switch of maintenance is waited for (Runs::ApplyJob#take_turn!)
  end

  # Tries again what is left. The tunnels' roots are held meanwhile, so no change of theirs lands under it.
  def retry_rename!(actor:)
    self.class.transaction do
      lock!
      next false if !rename_left? || rename_retry_refusal

      RootHold.take!(self, left_tunnels.map(&:first).uniq)
      update!(state: "applying", failure: nil, rename_step: left_tunnels.any? ? "rules_updated" : "hostnames_moved")
      update!(apply_run: Runs.start!(job_type: "apply", parameters: { root:, change_request: id, resume: "rename" }, actor:))
      Audit.record(actor:, action: Audit::Actions::RENAME_RETRIED, target: self, changes: { "left" => rename_left })
      true
    end
  rescue ActiveRecord::RecordNotUnique # another change took a root or the instance just now
    false
  end

  # Why an unmerged rename can't be approved or merged now, or nil: RenameRequest's refusals again, and that what it writes
  # is still what a rename opened now would.
  def rename_refusal
    return nil unless kind == "rename" && !merged?
    return "It is being rejected." if rejecting?

    instance = Instance.current.find_by(tenant: root, name: renamed_from) or return "#{renamed_from} is no longer in #{Tenants::Roots.label(root)}."
    form = RenameRequest.new(instance:, name: instance_name, dns_label: dns_to.to_s.split(".").first, change: self)
    return form.errors.full_messages.first unless form.valid?

    "What names #{renamed_from} changed since this was opened: reject it, then rename again." unless form.same_as?(self)
  end

  private

  RENAME_FILES = [ %w[write moved_from], %w[write], %w[delete], %w[services], %w[tunnel moved_from], %w[access_control moved_from], %w[tenant_access], %w[deploy_key], %w[old_keys] ].freeze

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
    own = [ Generated::Writer, Generated::ServicesFile, Generated::TunnelFile, Generated::InstanceKeyFile, Generated::OldKeysFile ].map { _1.path_for(root, renamed_from) }
    own << Generated::AccessControlFile.path_for(root, renamed_from)
    errors.add(:files, "can delete only #{renamed_from}'s own files") unless own.include?(path)
  end
end
