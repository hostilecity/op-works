# TENANT-RENAME (FR-S.7, FR-S.4, ADR 0023 points 1, 2, 7 and 8): "project" becomes "tenant". The four projects become
# legacy tenants keyed legacy/<name>, so a new tenant may share a legacy tenant's name, and every project-keyed column is
# renamed and its values rewritten, in one transaction. An ADR 0021 tenant (a tenants row keyed by its project, ready or
# awaiting its assignment) becomes a new tenant of the project's name: its OPNsense and ESXi objects already carry that
# name (t_<p>, opw_t_<p>, the tenants file key <p>), so nothing outside the database changes.
#
# Refused, changing nothing, while a tenant is part-way through a step (creating or deleting, or a tenant change open),
# while any run is queued or running, while two current instances share a name, or while a row names a project that
# isn't one of the four or a system root. The audit log isn't rewritten (FR-S.4): one tenants.renamed event records the
# mapping. Down reverses it, refused once a tenant has been created since (a mapped one deleted and made again included),
# a mapped tenant's root is written, a change has moved VMs between roots (source_root) or a legacy tenant is deleted.
#
# Plain SQL throughout: the models change with this migration.
class RenameProjectsToTenants < ActiveRecord::Migration[8.1]
  class Refused < StandardError; end

  LEGACY = %w[homealert fleet shadetree platform].freeze
  SYSTEM_ROOTS = %w[network host].freeze
  # Tables whose project column names the tenant an instance's records belong to.
  INSTANCE_TABLES = %w[instances instance_services backup_checks service_checks size_samples].freeze
  # The runs that are a tenant's own (ADR 0021's assignment and unassignment): keyed by the plain name.
  TENANT_RUNS = %w[tenant_assign tenant_unassign].freeze
  # Job types whose project parameter was a terraform_project (a VM project or a system root): now root.
  ROOT_PARAMETER_JOBS = %w[plan propose apply].freeze
  # The alert keys that named the project (Alerts::CheckJob): sizes.<p>.<vm>.<hash>, backups.<p>.<vm>, restore_test.<p>.<vm>.
  ALERT_KINDS = %w[sizes backups restore_test].freeze
  RENAMED = "tenants.renamed".freeze
  REVERTED = "tenants.rename_reverted".freeze

  def up
    refuse_up!
    mapped = select_values("SELECT project FROM tenants ORDER BY project")

    INSTANCE_TABLES.each { rename_column _1, :project, :tenant }
    name_index :backup_checks, %w[tenant name kind checked_at], "index_backup_checks_on_tenant_name_kind_checked_at"
    add_index :instances, :name, unique: true, where: "removed_at IS NULL", name: "index_instances_current_name"
    rename_column :runs, :project, :root
    rename_column :change_requests, :project, :root
    add_column :change_requests, :source_root, :string, limit: 64
    reshape_tenants_up

    INSTANCE_TABLES.each { |table| execute("UPDATE #{table} SET tenant = 'legacy/' || tenant WHERE tenant IN (#{list(LEGACY)})") }
    execute("UPDATE change_requests SET root = 'legacy/' || root WHERE root IN (#{list(LEGACY)})")
    execute("UPDATE runs SET root = 'legacy/' || root WHERE root IN (#{list(LEGACY)}) AND job_type NOT IN (#{list(TENANT_RUNS)})")
    rewrite_run_parameters_up
    rewrite_tenant_changes(from: "project", to: "tenant")
    rewrite_alerts { |kind, rest| (parts = rest.split(".", 2)).size == 2 && LEGACY.include?(parts[0]) ? "#{kind}.#{parts[1]}" : nil }

    LEGACY.each do |name|
      execute(<<~SQL.squish)
        INSERT INTO tenants (key, name, legacy, root, state_prefix, root_written, created_at, updated_at)
        VALUES (#{quote("legacy/#{name}")}, #{quote(name)}, TRUE, #{quote("tf-config/projects/#{name}")}, #{quote("projects/#{name}")}, TRUE, now(), now())
      SQL
    end
    audit(RENAMED, "legacy" => LEGACY.to_h { [ _1, "legacy/#{_1}" ] }, "mapped" => mapped.to_h { [ _1, _1 ] })
  end

  def down
    mapped = refuse_down!

    audit(REVERTED, "legacy" => LEGACY.to_h { [ "legacy/#{_1}", _1 ] }, "mapped" => mapped.to_h { [ _1, _1 ] })
    rewrite_alerts { |kind, rest| (tenant = tenant_of(rest.split(".", 2).first)) && "#{kind}.#{tenant}.#{rest}" }
    rewrite_tenant_changes(from: "tenant", to: "project")
    rewrite_run_parameters_down
    legacy = LEGACY.map { "legacy/#{_1}" }
    execute("UPDATE runs SET root = substring(root FROM 8) WHERE root IN (#{list(legacy)})")
    execute("UPDATE change_requests SET root = substring(root FROM 8) WHERE root IN (#{list(legacy)})")
    INSTANCE_TABLES.each { |table| execute("UPDATE #{table} SET tenant = substring(tenant FROM 8) WHERE tenant IN (#{list(legacy)})") }

    reshape_tenants_down
    remove_column :change_requests, :source_root
    rename_column :change_requests, :root, :project
    rename_column :runs, :root, :project
    remove_index :instances, name: "index_instances_current_name"
    INSTANCE_TABLES.each { rename_column _1, :tenant, :project }
    name_index :backup_checks, %w[project name kind checked_at], "idx_on_project_name_kind_checked_at_1b0f10856c"
  end

  private

  def refuse_up!
    busy = select_rows("SELECT project, state, change_request_id, assign_change_request_id, delete_change_request_id FROM tenants WHERE state IN ('creating', 'deleting') ORDER BY id").first
    if busy
      project, state, change, assign, delete = busy
      step = state == "deleting" ? "deleted" : "created"
      refuse!("Tenant #{project} is part-way through being #{step}: finish or close change ##{(state == 'deleting' ? delete : assign || change) || '?'} first.")
    end
    open = select_rows("SELECT id, files -> 0 -> 'tenants' ->> 'project' FROM change_requests WHERE kind = 'tenant' AND (#{PENDING}) ORDER BY id").first
    refuse!("Tenant #{open[1]} is part-way through a change: finish or close change ##{open[0]} first.") if open
    refuse_busy_runs!
    twice = select_rows("SELECT name, string_agg(project, ', ' ORDER BY project) FROM instances WHERE removed_at IS NULL GROUP BY name HAVING count(*) > 1 ORDER BY name").first
    refuse!("Two current instances are named #{twice[0]} (in #{twice[1]}): VM names must be unique across tenants. Retire one first.") if twice

    known = [ *LEGACY, *SYSTEM_ROOTS ]
    unknown = [ *INSTANCE_TABLES.map { "SELECT project FROM #{_1}" }, "SELECT project FROM runs WHERE project IS NOT NULL", "SELECT project FROM change_requests", "SELECT project FROM tenants" ]
              .flat_map { select_values(_1) }.uniq - known
    refuse!("#{unknown.sort.join(', ')} isn't one of the four projects (#{LEGACY.join(', ')}) or a system root: nothing would know it after the rename.") if unknown.any?
  end

  def refuse_down!
    refuse_busy_runs!
    deleted = select_value("SELECT name FROM tenants WHERE legacy AND deleted_at IS NOT NULL ORDER BY id LIMIT 1")
    refuse!("Legacy tenant #{deleted} is deleted: its project can't come back.") if deleted

    # By when it was made, not by name: a mapped tenant deleted and created again has its old name and a new row.
    renamed_at = select_value("SELECT max(occurred_at) FROM audit_events WHERE action = #{quote(RENAMED)}")
    created = select_values("SELECT key FROM tenants WHERE NOT legacy #{"AND created_at > #{quote(renamed_at)}" if renamed_at} ORDER BY key")
    refuse!("Tenant #{created.join(', ')} was created since the rename: a project can't hold it.") if created.any?
    written = select_value("SELECT key FROM tenants WHERE NOT legacy AND root_written ORDER BY key LIMIT 1")
    refuse!("Tenant #{written}'s root is written: its project's row can't hold it.") if written
    moved = select_value("SELECT id FROM change_requests WHERE source_root IS NOT NULL ORDER BY id LIMIT 1")
    refuse!("Change ##{moved} moved a VM between roots: a project has no source root to record it.") if moved

    select_values("SELECT key FROM tenants WHERE NOT legacy ORDER BY key")
  end

  PENDING = "state IN ('proposing', 'waiting_for_approval', 'applying') OR (state = 'failed' AND merge_sha IS NOT NULL)".freeze

  def refuse_busy_runs!
    run = select_rows("SELECT id, job_type, state FROM runs WHERE state IN ('queued', 'running') ORDER BY id LIMIT 1").first
    refuse!("Run ##{run[0]} (#{run[1]}) is #{run[2]}: wait for it to finish first.") if run
  end

  def refuse!(message) = raise(Refused, "TENANT-RENAME refused, nothing changed: #{message}")

  def reshape_tenants_up
    rename_column :tenants, :project, :key
    name_index :tenants, %w[key], "index_tenants_on_key"
    change_table :tenants, bulk: true do |t|
      t.string :name, limit: 24
      t.boolean :legacy, default: false, null: false
      t.string :root, limit: 255
      t.string :state_prefix, limit: 255
      t.boolean :root_written, default: false, null: false
      t.datetime :deleted_at
    end
    execute("UPDATE tenants SET name = key, root = 'tf-config/tenants/' || key, state_prefix = 'tenants/' || key")
    %i[name root state_prefix].each { change_column_null :tenants, _1, false }
    %i[posture vlan_id subnet state].each { change_column_null :tenants, _1, true }
    add_check_constraint :tenants, "name ~ '^[a-z][a-z0-9-]{0,23}$'", name: "tenants_name_shape"
    add_check_constraint :tenants, "key = CASE WHEN legacy THEN 'legacy/' || name ELSE name END", name: "tenants_key_from_name"
    add_check_constraint :tenants, "root = CASE WHEN legacy THEN 'tf-config/projects/' || name ELSE 'tf-config/tenants/' || name END " \
                                   "AND state_prefix = CASE WHEN legacy THEN 'projects/' || name ELSE 'tenants/' || name END", name: "tenants_root_from_name"
    add_check_constraint :tenants, "CASE WHEN legacy THEN posture IS NULL AND vlan_id IS NULL AND subnet IS NULL AND state IS NULL AND vlan_device IS NULL " \
                                   "AND interface_identifier IS NULL ELSE posture IS NOT NULL AND vlan_id IS NOT NULL AND subnet IS NOT NULL AND state IS NOT NULL END",
                         name: "tenants_network_only_new"
  end

  def reshape_tenants_down
    execute("DELETE FROM tenants WHERE legacy")
    %w[tenants_network_only_new tenants_root_from_name tenants_key_from_name tenants_name_shape].each { remove_check_constraint :tenants, name: _1 }
    %i[posture vlan_id subnet state].each { change_column_null :tenants, _1, false }
    change_table(:tenants, bulk: true) { |t| t.remove :name, :legacy, :root, :state_prefix, :root_written, :deleted_at }
    rename_column :tenants, :key, :project
    name_index :tenants, %w[project], "index_tenants_on_project"
  end

  # A run's project parameter becomes tenant, or root for a plan, propose or apply (whose value may be network or host),
  # with the value rewritten as the column is. A tenant's own run keeps the plain name.
  def rewrite_run_parameters_up
    execute(<<~SQL.squish)
      UPDATE runs SET parameters = (parameters - 'project') || jsonb_build_object(
        CASE WHEN job_type IN (#{list(ROOT_PARAMETER_JOBS)}) THEN 'root' ELSE 'tenant' END,
        CASE WHEN parameters ->> 'project' IN (#{list(LEGACY)}) AND job_type NOT IN (#{list(TENANT_RUNS)}) THEN 'legacy/' || (parameters ->> 'project') ELSE parameters -> 'project' #>> '{}' END)
      WHERE parameters ? 'project'
    SQL
  end

  def rewrite_run_parameters_down
    %w[tenant root].each do |key|
      execute(<<~SQL.squish)
        UPDATE runs SET parameters = (parameters - #{quote(key)}) || jsonb_build_object('project',
          CASE WHEN parameters ->> #{quote(key)} LIKE 'legacy/%' THEN substring(parameters ->> #{quote(key)} FROM 8) ELSE parameters ->> #{quote(key)} END)
        WHERE parameters ? #{quote(key)}
      SQL
    end
  end

  # A tenant change's files: [{ "tenants" => { "project" => p, "step" => ..., "entries" => [{ "project" => p, ... }] } }].
  # The tenant's own: plain names both ways.
  def rewrite_tenant_changes(from:, to:)
    select_rows("SELECT id, files FROM change_requests WHERE kind = 'tenant' ORDER BY id").each do |id, files|
      files = JSON.parse(files).map do |file|
        next file unless file["tenants"].is_a?(Hash)

        tenants = file["tenants"].to_h { |k, v| [ k == from ? to : k, v ] }
        tenants["entries"] = Array(tenants["entries"]).map { |entry| entry.to_h { |k, v| [ k == from ? to : k, v ] } }
        file.merge("tenants" => tenants)
      end
      execute("UPDATE change_requests SET files = #{quote(files.to_json)}::jsonb WHERE id = #{Integer(id)}")
    end
  end

  # Each alert key of a kind that named the project, rebuilt by the block (kind, the rest of the key) => new key or nil to
  # leave it. Two old keys that become one (the same VM name in two projects, one of them retired) keep the open alert,
  # else the latest; the other row, resolved, goes.
  def rewrite_alerts
    rows = select_rows("SELECT id, key, resolved_at FROM alerts WHERE #{ALERT_KINDS.map { "key LIKE #{quote("#{_1}.%")}" }.join(' OR ')} ORDER BY id")
    rows.filter_map { |id, key, resolved| [ id, yield(*key.split(".", 2)), resolved ] }.select { _2 }.group_by { _2 }.each do |key, same|
      keep = same.find { _3.nil? } || same.last
      drop = (same - [ keep ]).map(&:first)
      execute("DELETE FROM alerts WHERE id IN (#{drop.join(', ')})") if drop.any?
      execute("DELETE FROM alerts WHERE key = #{quote(key)} AND id <> #{Integer(keep[0])}")
      execute("UPDATE alerts SET key = #{quote(key)} WHERE id = #{Integer(keep[0])}")
    end
  end

  # Down: the project of the VM a tenant-free alert key names: its current instance's, else its latest retired one's.
  # Ambiguous only when no current VM has the name and two retired ones in different projects did; the latest wins, and
  # an alert about the other (resolved, since its VM is gone) gets the wrong project. Accepted: Up had already merged
  # such keys into one.
  def tenant_of(vm)
    tenant = select_value("SELECT tenant FROM instances WHERE name = #{quote(vm)} ORDER BY (removed_at IS NULL) DESC, removed_at DESC NULLS FIRST, id DESC LIMIT 1")
    tenant&.delete_prefix("legacy/")
  end

  def audit(action, changeset)
    execute(<<~SQL.squish)
      INSERT INTO audit_events (actor_type, actor_label, action, target_type, target_label, changeset, secrets_changed)
      VALUES ('system', 'system', #{quote(action)}, NULL, 'Tenants', #{quote(changeset.to_json)}::jsonb, '{}')
    SQL
  end

  # Gives the index on exactly these columns this name, whatever rename_column made of its old one.
  def name_index(table, columns, name)
    index = connection.indexes(table).find { _1.columns == columns } or raise "no index on #{table} (#{columns.join(', ')})"
    rename_index table, index.name, name unless index.name == name
  end

  def list(values) = values.map { quote(_1) }.join(", ")

  def quote(value) = connection.quote(value)

  def select_value(sql) = connection.select_value(sql)

  def select_values(sql) = connection.select_values(sql)

  def select_rows(sql) = connection.select_rows(sql)
end
