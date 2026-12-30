# What happened since to the instances and tenants of some changes, for their pages (ChangeSteps, ChangePage): the later
# runs of the work that follows an apply, the changes applied after, and which instances went or are there again. Each is
# one query, made when first asked for, however many changes there are, so a change's page and a long list read the same way.
class ChangeHistory
  # changes: every change that will be asked about.
  def initialize(changes)
    @changes = changes
  end

  # The changes made after change that rename, move, rebuild or end an instance of its name, or of one that such an
  # instance took later, oldest first: ChangeSteps follows its own instance through them.
  def later_changes(change) = placing.select { _1.id > change.id }

  # The services changes applied to the instance, oldest first.
  def services_changes(name) = services_applied.fetch(name, [])

  # When the instance went from git and vSphere, or nil.
  def removed_at(tenant, name) = removed[[ tenant, name ]]

  def tenant?(key) = tenants.include?(key)

  # Whether the instance is there now.
  def instance?(tenant, name) = there.include?([ tenant, name ])

  # Whether the change's volume is there, for a Detach still on an instance.
  def volume_left?(change) = volumes.key?(change.volume_path) && (change.kind != "volume_detach" || volumes[change.volume_path].present?)

  # Whether a later change is for the same: of its kind and file, about the same tenant or allow list.
  def made_again?(change)
    alike.fetch([ change.kind, change.target_path ], []).any? { _1.id > change.id && about(_1) == about(change) }
  end

  # The instance's services as main has them, in the first of these tenants that has any.
  def services(tenants, name) = tenants.filter_map { recorded_services[[ _1, name ]] }.first

  # The runs of a follow-up's job type that may be of one of the changes, oldest first.
  def runs(type) = follow_ups.fetch(type, [])

  # Whether another change recorded the run as its step.
  def of_another?(run, change) = taken.fetch(run.id, []).any? { _1 != change.id }

  # The latest run that checked the change, by id, or nil.
  def last_check(change) = checks[change.id.to_s]

  # The latest run started for the change, as ChangeRequest#latest_run has it, or nil: asked only of one that says it failed.
  def last_run(change) = last_runs[change.id.to_s]

  # Whether an instance or another change holding its name (ChangeRequest.holding), in any tenant, has it now.
  # The change's own retired instance, listed until the next plan, hasn't.
  def name_in_use?(change)
    current.any? { _1.name == change.instance_name && !retired_row?(_1, change) } || holders.fetch(change.instance_name, []).any? { _1 != change.id }
  end

  # Whether the change's instance is still there with the host in Fleet Security that the change is to retire.
  def same_host?(change) = change.fleet_host_id.present? && current.any? { [ _1.tenant, _1.name, _1.fleet_host_id ] == [ change.root, change.instance_name, change.fleet_host_id ] }

  private

  # Whether the row is the instance the change retired, not seen by a plan since: not one that was made again under the name.
  def retired_row?(instance, change)
    retired_at = change.apply_run&.finished_at if change.kind == "retire"
    retired_at.present? && instance.tenant == change.root && later_changes(change).none? { [ _1.instance_name, _1.renamed_from ].include?(change.instance_name) } && (instance.observed_at.nil? || instance.observed_at <= retired_at)
  end

  # Theirs, and those their instances took later (INSTANCE-RENAME).
  def names = (@names ||= InstanceNames.new.later(@changes.map(&:instance_name).uniq))

  def placing
    @placing ||= begin
      applied = of_files(ChangeRequest.where(kind: %w[request move rebuild retire], state: "applied"), instance_files)
      renames = ChangeRequest.where(kind: "rename").where.not(rename_step: nil)
      applied.or(renames.where(renamed_from: names)).or(of_files(renames, instance_files)).includes(:apply_run).order(:id).to_a
    end
  end

  def services_applied = (@services_applied ||= applied("services", names.map { "instance_#{_1}.services.yml" }))

  def instance_files = names.map { "instance_#{_1}.tf" }

  # By instance. Its name is its file's, in whichever root that is.
  def applied(kinds, files) = of_files(ChangeRequest.where(kind: kinds, state: "applied"), files).includes(:apply_run).order(:id).group_by(&:instance_name)

  def of_files(scope, files) = scope.where("regexp_replace(target_path, '^.*/', '') IN (?)", files)

  # An open rename holds the name it takes and the one it leaves (INSTANCE-RENAME).
  def holders
    @holders ||= begin
      open = of_files(ChangeRequest.holding, instance_files).or(ChangeRequest.holding.where(renamed_from: names)).to_a
      open.flat_map { |change| [ change.instance_name, change.renamed_from ].compact.uniq.map { [ _1, change.id ] } }.group_by(&:first).transform_values { |held| held.map(&:last) }
    end
  end

  def current = (@current ||= Instance.current.where(name: names).to_a)

  def there = (@there ||= Instance.current.pluck(:tenant, :name).to_set)

  def volumes = (@volumes ||= Volume.current.where(path: @changes.filter_map(&:volume_path)).pluck(:path, :instance_name).to_h)

  def alike = (@alike ||= ChangeRequest.where(kind: @changes.map(&:kind).uniq - ChangeRequest::SUPERSEDABLE_KINDS, target_path: @changes.map(&:target_path).uniq).to_a.group_by { [ _1.kind, _1.target_path ] })

  def about(change) = [ change.tenant_key, change.access_list&.fetch("name") ]

  def removed = (@removed ||= Instance.where(name: names).where.not(removed_at: nil).pluck(:tenant, :name, :removed_at).to_h { |tenant, name, at| [ [ tenant, name ], at ] })

  def tenants = (@tenants ||= Tenant.current.pluck(:key).to_set)

  def recorded_services = (@recorded_services ||= InstanceService.where(name: names).index_by { [ _1.tenant, _1.name ] })

  def follow_ups
    @follow_ups ||= begin
      runs = Run.where(job_type: ChangeStep::FOLLOWS.values.uniq, created_at: @changes.map(&:created_at).min..)
      runs.where("parameters->>'instance' IN (?)", names).or(runs.where("parameters->>'change_request' IN (?)", @changes.map { _1.id.to_s }))
          .or(runs.where(root: @changes.filter_map(&:tenant_key))).order(:id).group_by(&:job_type)
    end
  end

  def taken
    @taken ||= ChangeStep.where(run_id: Run::TENANT_STEPS.keys.flat_map { runs(_1) }.map(&:id)).pluck(:run_id, :change_request_id).group_by(&:first).transform_values { |rows| rows.map(&:last) }
  end

  def last_runs
    @last_runs ||= Run.where("parameters->>'change_request' IN (?)", @changes.select { _1.failure.present? }.map { _1.id.to_s }.presence || [ "" ])
                      .select("DISTINCT ON (parameters->>'change_request') runs.*").order(Arel.sql("parameters->>'change_request', id DESC")).index_by { _1.parameters["change_request"].to_s }
  end

  def checks
    @checks ||= Run.where(job_type: %w[propose service_propose]).where("parameters->>'change_request' IN (?)", @changes.map { _1.id.to_s })
                   .group(Arel.sql("parameters->>'change_request'")).maximum(:id)
  end
end
