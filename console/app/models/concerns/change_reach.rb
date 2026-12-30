# A change that also lets a tenant reach something (SERVICE-REACH, FR-4.1, FR-6.5): a services change, or a request, with the
# outbound rules its services need in the same pull request and under the same approval. The rules are applied first, in the
# network project, and stay whatever becomes of the rest.
#
# files: after the change's own, each tenant's access file those rules are in ({ "tenant_access" => ... }).
# reach: { "rules" => [rule], "opened_at" => when they were applied, or nil }. A rule is one that this change adds, by the id it
# has in its file, in the words the approval shows:
#   outbound  { "id" => "e1a2b3", "tenant" => whose rule it is, "to", "alias", "ports", "protocol" }
#   inbound   { "id" => "t1a2b3", "tenant" => the other tenant, whose rule it is, "from" => this one, "to", "vm", "port", "ports", "protocol" }
#             "opening" => true for one between rails of the one tenant (RailOpenings)
# The worker applies no network plan that does anything but add these (Runs::ReachWork).
#
# Who uses a PostgreSQL (POSTGRES-LISTEN, PostgresUse) is such a change too. Its rule is the opening of the port to the rail in front:
#   { "id" => "o1a2b3", "opening" => true, "tenant", "from" => the rail in front, "to", "vm", "port", "ports", "protocol" }
# "use" says for whom it is. With "closes" => true its rules go instead, and "port" is what is exposed, or isn't any more, once they are applied.
module ChangeReach
  extend ActiveSupport::Concern

  KINDS = %w[services request].freeze

  included do
    validate :reach_matches_files, if: -> { reach.present? || (KINDS.include?(kind) && reach_files.any?) }
    # Holds the tenants' access files it writes: until its rules are applied, as nothing changes them after that.
    scope :holding_rules, -> { pending.where("change_requests.reach IS NULL OR change_requests.reach->>'opened_at' IS NULL") }
    # Its rules are still to be applied.
    scope :opening_reach, -> { pending.where("change_requests.reach IS NOT NULL AND change_requests.reach->>'opened_at' IS NULL") }
  end

  def reach_files = KINDS.include?(kind) && files_shaped? ? files.select { _1.key?("tenant_access") || (_1.key?("delete") && Generated::TenantAccessFile::PATH.match?(_1["delete"].to_s)) } : []

  # Its files without those, nor an app's sign-in (ChangeOnline).
  def own_files = files - reach_files - sign_in_files

  def reach_rules = Array(reach.to_h["rules"])

  # Its rules are still to be applied.
  def opens_reach? = reach_rules.any? && reach["opened_at"].nil?

  # Who is to use PostgreSQL (PostgresUse): OTHERS or OWN, or nil for a change that is of nothing like it.
  def use = reach.to_h["use"]

  # Those of its rules that open PostgreSQL's port, or close it. An app's between rails is an "opening" too (OnlineReach).
  def use_openings = use || reach.to_h["port"] ? reach_rules.select { _1["opening"] } : []

  # Main lets others use PostgreSQL, and it isn't done: it is tried again, or taken back (PostgresUse#ending). Not while rules for what
  # an install must reach are left to apply, which only it would.
  def use_to_take_back? = use == PostgresUse::OTHERS && merged? && (failed? || waiting_for_approval?) && (!opens_reach? || reach_rules == use_openings)

  # Main no longer says what this one, merged, was to do: it was changed back on GitHub, or by a change merged there. Nothing of it is
  # left to finish, and it would hold the instance's other changes for good. What main says then is the next one's to say (PostgresUse.unsaid?).
  # rules_off: whether main's rules file was changed back too. If its rules were never applied, nothing has them then, and the file is as the
  # change before left it (ChangeRequest.tenant_access_state). Applied, they are in the firewall until its port is closed.
  def end_off_main!(actor:, rules_off:)
    with_lock do
      was = state
      update!(state: "superseded", replan_head_sha: nil, failure: "Main no longer has it, so it ended. #{PostgresUse.stays(self) || 'Nothing more was done.'}",
              reach: rules_off && opens_reach? ? reach.merge("off_main" => true) : reach)
      Audit.record(actor:, action: Audit::Actions::CHANGE_SUPERSEDED, target: self, changes: { "state" => [ was, "superseded" ] })
    end
  end

  # Its rules go, and none is made.
  def closes_reach? = reach.to_h["closes"] == true

  def reach_opened? = reach_rules.any? && reach["opened_at"].present?

  def reach_opened!
    update_columns(reach: reach.merge("opened_at" => Time.current.utc.iso8601))
    expose_online!
  end

  # The roots it plans, its rules' first, and whose Terraform locks it takes.
  def planned_roots = opens_reach? ? [ Tenants::Roots::NETWORK, *roots ] : roots

  # The aliases its rules are to.
  def reach_aliases = reach_rules.filter_map { _1["alias"] }.uniq

  # The change to finish before this one is merged, or nil: one that main has and whose network rules aren't all applied. The plans of
  # both would hold the rules of both, so each would be refused for the other's, and neither could be rejected. A change with rules of
  # its own waits for any such change; one whose plan may add no other rule waits for those with rules to open.
  def rules_first(applying: true)
    return if merged?

    open = if opens_reach? then self.class.open_on([ Tenants::Roots::NETWORK ], except: id)
    elsif adds_no_rules? then self.class.opening_reach.where.not(id:).order(:id)
    end
    open&.where&.not(merge_sha: nil)&.find { applying || !_1.applying? }
  end

  def self.rules_first_words(change) = "Finish change ##{change.id} first: #{%w[move revert tenant].include?(change.kind) ? "it isn't done yet" : "its firewall rules aren't in place yet"}"

  # Why it can't be approved now, or nil: another's rules come first, or an alias that the last sync no longer found. One being applied
  # is only waited for (Runs::ApplyJob#earlier_apply).
  def reach_refusal
    return unless waiting_for_approval?
    return "#{ChangeReach.rules_first_words(rules_before)}." if rules_before
    return unless opens_reach?

    gone = reach_aliases - OpnsenseAlias.present.where(name: reach_aliases).pluck(:name)
    "OPNsense has no #{'alias'.pluralize(gone.size)} #{gone.to_sentence} any more. Make #{gone.one? ? 'it' : 'them'} again and sync#{', or reject this change' unless merged?}." if gone.any?
  end

  # rules_first, for its page.
  def rules_before = rules_first(applying: false)

  private

  # Its network plan is refused for a rule it doesn't list, or for any new one.
  def adds_no_rules? = kind == "access_migrate" || (kind == "tenant" && %w[drop remove].include?(tenant_step)) || (kind == "rename" && roots.include?(Tenants::Roots::NETWORK))

  # Every rule it says is in a file that it writes, and no file is written for anything else. Its rules' files come last, but for its
  # instance's deploy key (InstanceKey).
  def reach_matches_files
    return errors.add(:reach, "is for a service's change or a request") unless KINDS.include?(kind)

    written = reach_files.to_h { |file| file.key?("delete") ? [ Generated::TenantAccessFile::PATH.match(file["delete"])[:tenant], {} ] : [ file["tenant_access"]["tenant"], file["tenant_access"]["state"].to_h ] }
    said = reach_rules.group_by { _1["tenant"] }
    fits = written.keys.sort == said.keys.sort && said.all? do |tenant, rules|
      ids = Array(written[tenant]["egress"]).map { _1["id"] } + Array(written[tenant]["rules"]).flat_map { |rule| Array(rule["targets"]).map { _1["id"] } } + Array(written[tenant]["openings"]).map { _1["id"] }
      closes_reach? ? !ids.intersect?(rules.map { _1["id"] }) : (rules.map { _1["id"] } - ids).empty?
    end
    errors.add(:reach, "must be the rules its files add") unless fits && (files - key_files).last(written.size) == reach_files
  end
end
