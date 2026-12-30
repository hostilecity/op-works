# Activity's changes (ACTIVITY-CHANGES, FR-1.4; mockup activity-v3.html): every change, newest first, one status each,
# filtered by tenant, type, instance and status from the query parameters. Read-only.
#
# A change's status is its page's (ChangePage), never worked out again here: the Status filter asks SQL only what a
# change's own columns settle, and ChangePage for the few applied ones whose steps have a say (ChangeSteps.undecided).
class ChangeList
  include ActivityFilters

  PARAMS = %i[type instance status tenant before after].freeze
  # What a change is about. Growing a system disk is a resize by kind and a disk to who asks for it.
  TYPES = { "instances" => "Instances", "disks" => "Disks", "services" => "Services", "access" => "Access", "tenants" => "Tenants" }.freeze
  KINDS = {
    "instances" => %w[request rename resize rebuild retire move rail_move tidy revert put_back], "disks" => %w[volume_add volume_attach volume_grow volume_detach volume_delete], "services" => %w[services agent_version],
    "access" => %w[access access_migrate access_control access_list ssh_key], "tenants" => %w[tenant tenant_root deploy_key]
  }.freeze
  # What the list's first row offers beside All, with how many there are (NEW-LOOK); the Status select has every status.
  SEGMENTS = { "needs_you" => "Needs you", "in_progress" => "Under way", "needs_attention" => "Didn't finish" }.freeze
  STATUSES = { **SEGMENTS, "done" => "Done", "not_done" => "Not done" }.freeze
  SYSTEM_DISK = "kind = 'resize' AND title LIKE 'Grow %'".freeze

  attr_reader :type, :status

  def initialize(params = {}, instances: Instance.current)
    filter_place(params, instances)
    @type = params[:type].presence_in(TYPES.keys)
    @status = params[:status].presence_in(ChangePage::GROUPS.keys)
    @keyset = Keyset.new(scope, column: :created_at, per_page: PER_PAGE, before: params[:before], after: params[:after])
  end

  def page = (@page ||= @keyset.page)

  # The page's changes as their own pages say them.
  def pages = (@pages ||= ChangePage.for(page.records))

  # The filters in use, for links that keep them (pages).
  def filter_params = { type:, instance:, status:, tenant: }.compact

  # How many changes each segment has, under the other filters.
  def counts = (@counts ||= SEGMENTS.keys.index_with { |group| placed.where(id: in_group(group).select(:id)).count })

  # Every matching change, in no particular order. As a condition of its own: a merge would take the place of the tenant's.
  def scope = status ? placed.where(id: in_group(status).select(:id)) : placed

  # The type a change is of, as the Type filter has it.
  def self.type_of(change) = system_disk?(change) ? "disks" : KINDS.find { |_, kinds| kinds.include?(change.kind) }.first

  # As SYSTEM_DISK says it to SQL.
  def self.system_disk?(change) = change.kind == "resize" && change.title.to_s.start_with?("Grow ")

  # A tenant's changes, its retired instances' too, as its page has them.
  def self.of_tenant(key) = ChangeRequest.for_tenant(key, Instance.where(tenant: key).distinct.pluck(:name))

  private

  # Under every filter but the status.
  def placed
    scope = ChangeRequest.all
    scope = scope.where(id: self.class.of_tenant(tenant).select(:id)) if tenant
    scope = of_type(scope) if type
    instance ? of_instance(scope) : scope
  end

  def in_group(group) = ChangePage.in_group(group, undecided: @undecided ||= ChangePage.undecided)

  def of_type(scope)
    kinds = scope.where(kind: KINDS.fetch(type))
    case type
    when "instances" then kinds.where.not(SYSTEM_DISK)
    when "disks" then kinds.or(scope.where(SYSTEM_DISK))
    else kinds
    end
  end

  # The changes of its files, in its tenant or on the way in or out of it, and its rules, which the network project has.
  # Under each name it had too (InstanceNames), and a rename under way from the one it has.
  def of_instance(scope)
    key, name = instance_key
    spans = InstanceNames.new.spans(key, name)
    named = spans.map { |span| ChangeRequest.in_span(of_name(span.name), span) }.reduce(:or)
    leaving = ChangeRequest.in_span(ChangeRequest.where(kind: "rename", root: key, renamed_from: name), spans.first)
    scope.where("root = :key OR source_root = :key OR root = :network", key:, network: Tenants::Roots::NETWORK).merge(named.or(leaving)).or(scope.merge(online_as(spans)))
  end

  # What put it online, which is its tunnel's instance's change (ChangeOnline).
  def online_as(spans)
    spans.map { |span| ChangeRequest.in_span(ChangeRequest.where("change_requests.online ->> 'tenant' = ? AND change_requests.online ->> 'instance' = ?", instance_key.first, span.name), span) }.reduce(:or)
  end

  def of_name(name)
    ChangeRequest.where("target_path ~ ?", "/(instance|access|access_control|import|removed)_#{Regexp.escape(name)}\\.(services\\.yml|tf)$").or(ChangeRequest.where("files @> ?", [ { put_back: { name: } } ].to_json))
  end
end
