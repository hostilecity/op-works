require "rails_helper"
require Rails.root.join("db/migrate/20261213110000_rename_projects_to_tenants.rb").to_s

# TENANT-RENAME's key migration (ADR 0023 point 7), both ways, against the real PostgreSQL. Each example takes the
# database down to the schema before it, fills it with representative rows of the old shape by plain SQL, and runs the
# migration up and down again; PostgreSQL's DDL is transactional, so the example's transaction undoes all of it. The
# models aren't used while the old schema is in place.
RSpec.describe RenameProjectsToTenants do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new }
  let(:now) { "now()" }

  around do |example|
    verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    example.run
  ensure
    ActiveRecord::Migration.verbose = verbose
    [ Instance, InstanceService, BackupCheck, ServiceCheck, SizeSample, Run, ChangeRequest, Tenant, Alert, AuditEvent ].each(&:reset_column_information)
  end

  before { migration.migrate(:down) } # the schema the migration starts from, with no legacy rows

  def sql(statement) = connection.execute(statement)

  def value(statement) = connection.select_value(statement)

  def rows(statement) = connection.select_rows(statement)

  def json(text) = JSON.parse(text)

  def quote(value) = connection.quote(value.is_a?(Hash) || value.is_a?(Array) ? value.to_json : value)

  def run!(job_type, parameters, project: parameters["project"], state: "succeeded")
    value(<<~SQL)
      INSERT INTO runs (job_type, state, parameters, project, started_by_type, started_by_label, created_at, updated_at)
      VALUES (#{quote(job_type)}, #{quote(state)}, #{quote(parameters)}::jsonb, #{quote(project)}, 'system', 'system', now(), now()) RETURNING id
    SQL
  end

  def change!(project, kind, files, target_path, state: "applied", merge_sha: nil)
    value(<<~SQL)
      INSERT INTO change_requests (project, title, kind, files, state, requested_by_type, requested_by_label, target_path, merge_sha, created_at, updated_at)
      VALUES (#{quote(project)}, 'x', #{quote(kind)}, #{quote(files)}::jsonb, #{quote(state)}, 'system', 'system', #{quote(target_path)}, #{quote(merge_sha)}, now(), now()) RETURNING id
    SQL
  end

  def instance!(project, name, removed: false, network: "public")
    sql("INSERT INTO instances (project, name, address, in_git, network, removed_at, created_at, updated_at) VALUES " \
        "(#{quote(project)}, #{quote(name)}, #{quote("module.#{name}")}, TRUE, #{quote(network)}, #{removed ? 'now()' : 'NULL'}, now(), now())")
  end

  def tenant!(project, state: "ready", vlan: 2701, subnet: "10.27.192.0/28", interface: "opt9")
    value("INSERT INTO tenants (project, posture, vlan_id, subnet, state, interface_identifier, created_at, updated_at) VALUES " \
          "(#{quote(project)}, 'protected', #{vlan}, #{quote(subnet)}, #{quote(state)}, #{quote(interface)}, now(), now()) RETURNING id")
  end

  def alert!(key, resolved: false)
    sql("INSERT INTO alerts (key, subject, first_raised_at, resolved_at, created_at, updated_at) VALUES (#{quote(key)}, 'x', now(), #{resolved ? 'now()' : 'NULL'}, now(), now())")
  end

  def tenant_files(project, step) = [ { "tenants" => { "project" => project, "step" => step, "entries" => [ { "project" => project, "name" => "t_#{project}", "vlan" => 2701 } ] } } ]

  def audit_rows = rows("SELECT id, action, target_label, changeset::text FROM audit_events ORDER BY id")

  # What every project-keyed column, JSON key and alert key holds, to compare after up and down.
  def snapshot(column)
    instance_column = column == :project ? "project" : "tenant"
    root_column = column == :project ? "project" : "root"
    {
      instances: rows("SELECT #{instance_column}, name FROM instances ORDER BY name, id"),
      services: rows("SELECT #{instance_column}, name FROM instance_services ORDER BY name"),
      backups: rows("SELECT #{instance_column}, name FROM backup_checks ORDER BY id"),
      checks: rows("SELECT #{instance_column}, name FROM service_checks ORDER BY id"),
      sizes: rows("SELECT #{instance_column}, name FROM size_samples ORDER BY id"),
      runs: rows("SELECT job_type, #{root_column}, parameters::text FROM runs ORDER BY id").map { [ _1, _2, json(_3) ] },
      changes: rows("SELECT kind, #{root_column}, files::text FROM change_requests ORDER BY id").map { [ _1, _2, json(_3) ] },
      alerts: rows("SELECT key FROM alerts ORDER BY id").flatten
    }
  end

  # A console as it stands before the migration: the four projects' rows, the system roots' runs and changes, a ready ADR
  # 0021 tenant of fleet with its two changes, its assignment run and a VM requested into it, and alerts of each kind.
  def fill
    instance!("fleet", "sandbox")
    instance!("fleet", "web", network: "tenant") # requested into fleet's ADR 0021 tenant: its file is in projects/fleet
    instance!("platform", "console", network: "protected")
    instance!("homealert", "security")
    instance!("shadetree", "shadetree")
    instance!("shadetree", "web", removed: true) # a retired namesake: only current names must be unique
    sql("INSERT INTO instance_services (project, name, state, services, commit_sha, synced_at, created_at, updated_at) " \
        "VALUES ('shadetree', 'shadetree', 'generated', '{}', #{quote('a' * 40)}, now(), now(), now())")
    plan = run!("plan", { "project" => "fleet" })
    sql("INSERT INTO backup_checks (project, name, kind, state, checked_at) VALUES ('fleet', 'sandbox', 'status', 'ok', now())")
    sql("INSERT INTO service_checks (project, name, run_id, state, checked_at, created_at, updated_at) VALUES ('fleet', 'sandbox', #{plan}, 'in_sync', now(), now(), now())")
    sql("INSERT INTO size_samples (project, name, kind, subject, bytes, taken_at) VALUES ('homealert', 'security', 'filesystem', '/', 1, now())")
    run!("plan", { "project" => "network" })
    run!("propose", { "project" => "fleet", "change_request" => 1 })
    run!("service_check", { "project" => "shadetree", "instance" => "shadetree" })
    run!("tenant_assign", { "project" => "fleet", "step" => "assign" })
    run!("integration_check", { "integration" => "vsphere" }, project: nil)
    change!("fleet", "request", [ { "write" => { "name" => "web", "network" => "tenant" } } ], "tf-config/projects/fleet/instance_web.tf", merge_sha: "c" * 40)
    change!("network", "tenant", tenant_files("fleet", "create"), "tf-config/generated/tenants.tfvars", merge_sha: "c" * 40)
    change!("network", "tenant", tenant_files("fleet", "assign"), "tf-config/generated/tenants.tfvars", merge_sha: "d" * 40)
    change!("network", "access", [ { "access" => { "name" => "web", "state" => { "network" => "tenant", "tenant" => "fleet" } } } ], "tf-config/projects/network/access_web.tf")
    tenant!("fleet")
    alert!("sizes.homealert.security.0123456789abcdef")
    alert!("backups.fleet.sandbox")
    alert!("restore_test.shadetree.shadetree")
    alert!("integration.vsphere") # not a kind that named a project
    sql("INSERT INTO audit_events (actor_type, actor_label, action, target_label, changeset) VALUES ('system', 'system', 'run.started', 'Plan #1 · fleet', '{\"project\": \"fleet\"}')")
  end

  it "rekeys every project-keyed column and JSON key, maps the ADR 0021 tenant, records one event and rewrites no audit row; down puts it all back" do
    fill
    before = snapshot(:project)
    audited = audit_rows
    migration.migrate(:up)

    after = snapshot(:tenant)
    expect(after[:instances]).to eq([ [ "legacy/platform", "console" ], [ "legacy/fleet", "sandbox" ], [ "legacy/homealert", "security" ], [ "legacy/shadetree", "shadetree" ], [ "legacy/fleet", "web" ],
                                     [ "legacy/shadetree", "web" ] ])
    expect(after.values_at(:services, :backups, :checks, :sizes)).to eq([ [ %w[legacy/shadetree shadetree] ], [ %w[legacy/fleet sandbox] ], [ %w[legacy/fleet sandbox] ],
                                                                           [ %w[legacy/homealert security] ] ])
    expect(after[:runs]).to eq([ [ "plan", "legacy/fleet", { "root" => "legacy/fleet" } ], [ "plan", "network", { "root" => "network" } ],
                                 [ "propose", "legacy/fleet", { "root" => "legacy/fleet", "change_request" => 1 } ],
                                 [ "service_check", "legacy/shadetree", { "tenant" => "legacy/shadetree", "instance" => "shadetree" } ],
                                 [ "tenant_assign", "fleet", { "tenant" => "fleet", "step" => "assign" } ], # the tenant's own run: its plain name
                                 [ "integration_check", nil, { "integration" => "vsphere" } ] ])
    expect(after[:changes].map { _1.first(2) }).to eq([ %w[request legacy/fleet], %w[tenant network], %w[tenant network], %w[access network] ])
    expect(after[:changes][1].last).to eq([ { "tenants" => { "tenant" => "fleet", "step" => "create", "entries" => [ { "tenant" => "fleet", "name" => "t_fleet", "vlan" => 2701 } ] } } ])
    expect(after[:changes][3].last).to eq(before[:changes][3].last) # an access file names its tenant by name already: no rewrite
    expect(after[:alerts]).to eq([ "sizes.security.0123456789abcdef", "backups.sandbox", "restore_test.shadetree", "integration.vsphere" ])
    expect(value("SELECT count(*) FROM change_requests WHERE source_root IS NOT NULL")).to eq(0)

    tenants = rows("SELECT key, name, legacy, root, state_prefix, root_written, posture, vlan_id, state, interface_identifier FROM tenants ORDER BY legacy, key")
    expect(tenants).to eq([ [ "fleet", "fleet", false, "tf-config/tenants/fleet", "tenants/fleet", false, "protected", 2701, "ready", "opt9" ],
                            [ "legacy/fleet", "fleet", true, "tf-config/projects/fleet", "projects/fleet", true, nil, nil, nil, nil ],
                            [ "legacy/homealert", "homealert", true, "tf-config/projects/homealert", "projects/homealert", true, nil, nil, nil, nil ],
                            [ "legacy/platform", "platform", true, "tf-config/projects/platform", "projects/platform", true, nil, nil, nil, nil ],
                            [ "legacy/shadetree", "shadetree", true, "tf-config/projects/shadetree", "projects/shadetree", true, nil, nil, nil, nil ] ])

    expect(audit_rows.first(audited.size)).to eq(audited) # FR-S.4: nothing recorded is rewritten
    event = audit_rows.last
    expect(event[1..2]).to eq([ "tenants.renamed", "Tenants" ])
    expect(json(event[3])).to eq("legacy" => { "homealert" => "legacy/homealert", "fleet" => "legacy/fleet", "shadetree" => "legacy/shadetree", "platform" => "legacy/platform" },
                                 "mapped" => { "fleet" => "fleet" })
    expect { sql("UPDATE audit_events SET changeset = '{}' WHERE id = #{event[0]}") }.to raise_error(ActiveRecord::StatementInvalid, /append-only/)
  end

  it "leaves the console as the app reads it: legacy tenants, the mapped tenant counting the VM on its /28, and unique current names" do
    fill
    migration.migrate(:up)
    [ Instance, Run, ChangeRequest, Tenant ].each(&:reset_column_information)
    fleet = Tenant.find_by!(key: "fleet")
    expect(fleet.network_tenant).to eq(fleet)
    expect(Tenant.find_by!(key: "legacy/fleet").network_tenant).to eq(fleet)
    expect(fleet.vm_count).to eq(1) # web: legacy/fleet's VM on tenant fleet's port group
    expect(Instance.find_by!(name: "web", removed_at: nil).instance_file).to eq("tf-config/projects/fleet/instance_web.tf")
    expect(ChangeRequest.find_by!(kind: "tenant", merge_sha: "d" * 40).tenant_key).to eq("fleet")
    expect(Tenant.find_by!(key: "legacy/platform")).to be_valid
    expect(fleet).to be_valid
    expect { sql("INSERT INTO instances (tenant, name, address, created_at, updated_at) VALUES ('legacy/homealert', 'sandbox', 'module.sandbox', now(), now())") }
      .to raise_error(ActiveRecord::RecordNotUnique, /index_instances_current_name/)
  end

  it "reverses it, putting every key, alert and the mapped tenant's row back, and records that it did" do
    fill
    before = snapshot(:project)
    tenants = rows("SELECT project, posture, vlan_id, subnet::text, state, interface_identifier FROM tenants ORDER BY id")
    migration.migrate(:up)
    migration.migrate(:down)
    expect(snapshot(:project)).to eq(before)
    expect(rows("SELECT project, posture, vlan_id, subnet::text, state, interface_identifier FROM tenants ORDER BY id")).to eq(tenants)
    expect(connection.column_exists?(:tenants, :legacy)).to be(false)
    expect(connection.column_exists?(:change_requests, :source_root)).to be(false)
    expect(connection.index_exists?(:instances, :name, name: "index_instances_current_name")).to be(false)
    expect(connection.index_name_exists?(:backup_checks, "idx_on_project_name_kind_checked_at_1b0f10856c")).to be(true)
    expect(rows("SELECT action FROM audit_events ORDER BY id").flatten.last(2)).to eq([ "tenants.renamed", "tenants.rename_reverted" ])
    migration.migrate(:up) # and up again, as after a rollback and a redeploy
    expect(snapshot(:tenant)[:alerts]).to include("backups.sandbox")
  end

  it "keeps the open alert when two old keys become one, and leaves an alert of a VM it can't find on the way down" do
    instance!("fleet", "web")
    instance!("shadetree", "web", removed: true)
    alert!("backups.shadetree.web", resolved: true)
    alert!("backups.fleet.web")
    alert!("backups.homealert.lost", resolved: true)
    migration.migrate(:up)
    expect(rows("SELECT key, resolved_at IS NULL FROM alerts ORDER BY key")).to eq([ [ "backups.lost", false ], [ "backups.web", true ] ])
    sql("DELETE FROM instances WHERE name = 'lost'")
    migration.migrate(:down)
    expect(rows("SELECT key FROM alerts ORDER BY key").flatten).to eq([ "backups.fleet.web", "backups.lost" ])
  end

  it "maps a tenant still awaiting its assignment, and rewrites a service apply's project and no pre-registration's" do
    tenant!("shadetree", state: "awaiting_assignment", interface: nil)
    instance!("shadetree", "shadetree")
    apply = run!("service_apply", { "project" => "shadetree", "change_request" => 7 })
    preregister = run!("fleet_preregister", { "change_request" => 7 }, project: nil)
    before = snapshot(:project)
    migration.migrate(:up)
    expect(rows("SELECT key, legacy, state, root_written FROM tenants WHERE NOT legacy")).to eq([ [ "shadetree", false, "awaiting_assignment", false ] ])
    expect(rows("SELECT id, root, parameters::text FROM runs ORDER BY id").map { [ _1, _2, json(_3) ] })
      .to eq([ [ apply, "legacy/shadetree", { "tenant" => "legacy/shadetree", "change_request" => 7 } ], [ preregister, nil, { "change_request" => 7 } ] ])
    migration.migrate(:down)
    expect(snapshot(:project)).to eq(before)
    expect(value("SELECT state FROM tenants WHERE project = 'shadetree'")).to eq("awaiting_assignment")
  end

  it "leaves VM-DNS-ZONE's data as it is: the zones Cloudflare's check recorded, and each VM's recorded zone" do
    integration = cloudflare_checked!("example.net", "getshadetree.com")
    results = integration.reload.check_results
    zoned = { "name" => "sandbox", "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "getshadetree.com" }
    sql("INSERT INTO instances (project, name, address, in_git, network, file_values, created_at, updated_at) " \
        "VALUES ('fleet', 'sandbox', 'module.sandbox', TRUE, 'public', #{quote(zoned)}::jsonb, now(), now())")
    change!("fleet", "resize", [ { "write" => zoned } ], "tf-config/projects/fleet/instance_sandbox.tf")
    recorded = -> { [ json(value("SELECT file_values::text FROM instances")), json(value("SELECT files::text FROM change_requests")), integration.reload.check_results ] }
    migration.migrate(:up)
    expect(value("SELECT tenant FROM instances")).to eq("legacy/fleet")
    expect(recorded.()).to eq([ zoned, [ { "write" => zoned } ], results ])
    migration.migrate(:down)
    expect(recorded.()).to eq([ zoned, [ { "write" => zoned } ], results ])
  end

  describe "refusing, changing nothing" do
    def refused(message)
      expect { migration.migrate(:up) }.to raise_error(described_class::Refused, "TENANT-RENAME refused, nothing changed: #{message}")
      expect(connection.column_exists?(:instances, :project)).to be(true)
      expect(value("SELECT count(*) FROM audit_events WHERE action = 'tenants.renamed'")).to eq(0)
    end

    it "refuses while a tenant is being created or deleted, or a tenant change is open" do
      first = change!("network", "tenant", tenant_files("fleet", "create"), "tf-config/generated/tenants.tfvars", state: "waiting_for_approval")
      id = tenant!("fleet", state: "creating", interface: nil)
      sql("UPDATE tenants SET change_request_id = #{first} WHERE id = #{id}")
      refused("Tenant fleet is part-way through being created: finish or close change ##{first} first.")
      second = change!("network", "tenant", tenant_files("fleet", "assign"), "tf-config/generated/tenant2", state: "proposing")
      sql("UPDATE tenants SET assign_change_request_id = #{second} WHERE id = #{id}")
      refused("Tenant fleet is part-way through being created: finish or close change ##{second} first.")
      sql("UPDATE tenants SET state = 'deleting', delete_change_request_id = NULL WHERE id = #{id}")
      refused("Tenant fleet is part-way through being deleted: finish or close change #? first.")
      sql("UPDATE tenants SET state = 'ready'")
      sql("UPDATE change_requests SET state = 'applied' WHERE id = #{second}")
      refused("Tenant fleet is part-way through a change: finish or close change ##{first} first.") # still waiting for approval
      sql("UPDATE change_requests SET state = 'failed', merge_sha = #{quote('e' * 40)} WHERE id = #{first}") # merged, not applied: still open
      refused("Tenant fleet is part-way through a change: finish or close change ##{first} first.")
    end

    it "refuses while a run is queued or running" do
      queued = run!("plan", { "project" => "fleet" }, state: "queued")
      refused("Run ##{queued} (plan) is queued: wait for it to finish first.")
      sql("UPDATE runs SET state = 'running' WHERE id = #{queued}")
      refused("Run ##{queued} (plan) is running: wait for it to finish first.")
    end

    it "refuses while two current instances share a name, and a value that isn't one of the four projects" do
      instance!("fleet", "web")
      instance!("shadetree", "web")
      refused("Two current instances are named web (in fleet, shadetree): VM names must be unique across tenants. Retire one first.")
      sql("UPDATE instances SET removed_at = now() WHERE project = 'shadetree'")
      run!("plan", { "project" => "elsewhere" })
      refused("elsewhere isn't one of the four projects (homealert, fleet, shadetree, platform) or a system root: nothing would know it after the rename.")
      sql("DELETE FROM runs")
      tenant!("elsewhere")
      refused("elsewhere isn't one of the four projects (homealert, fleet, shadetree, platform) or a system root: nothing would know it after the rename.")
    end
  end

  describe "refusing to go down" do
    before { migration.migrate(:up) }

    def refused(message) = expect { migration.migrate(:down) }.to raise_error(described_class::Refused, "TENANT-RENAME refused, nothing changed: #{message}")

    # Made after the rename: clock_timestamp(), since the example is one transaction and now() is when it began.
    def new_tenant_row(name, vlan: 2801, subnet: "10.28.192.0/28")
      sql("INSERT INTO tenants (key, name, root, state_prefix, posture, vlan_id, subnet, state, created_at, updated_at) VALUES (#{quote(name)}, #{quote(name)}, " \
          "#{quote("tf-config/tenants/#{name}")}, #{quote("tenants/#{name}")}, 'public', #{vlan}, #{quote(subnet)}, 'ready', clock_timestamp(), clock_timestamp())")
    end

    it "refuses once a tenant has been created since, a VM moved between roots, a legacy tenant is deleted, or a run is busy" do
      new_tenant_row("web")
      refused("Tenant web was created since the rename: a project can't hold it.")
      sql("DELETE FROM tenants WHERE key = 'web'")
      moved = value("INSERT INTO change_requests (root, source_root, title, kind, files, state, requested_by_type, requested_by_label, target_path, created_at, updated_at) " \
                    "VALUES ('legacy/fleet', 'legacy/shadetree', 'x', 'request', '[]', 'applied', 'system', 'system', 'tf-config/projects/fleet/instance_web.tf', now(), now()) RETURNING id")
      refused("Change ##{moved} moved a VM between roots: a project has no source root to record it.")
      sql("DELETE FROM change_requests")
      sql("UPDATE tenants SET deleted_at = now() WHERE key = 'legacy/homealert'")
      refused("Legacy tenant homealert is deleted: its project can't come back.")
      sql("UPDATE tenants SET deleted_at = NULL")
      queued = value("INSERT INTO runs (job_type, state, parameters, root, started_by_type, started_by_label, created_at, updated_at) " \
                     "VALUES ('plan', 'queued', '{\"root\": \"legacy/fleet\"}', 'legacy/fleet', 'system', 'system', now(), now()) RETURNING id")
      refused("Run ##{queued} (plan) is queued: wait for it to finish first.")
    end

    it "refuses once a mapped tenant's root is written" do
      migration.migrate(:down)
      tenant!("fleet")
      migration.migrate(:up)
      sql("UPDATE tenants SET root_written = TRUE WHERE key = 'fleet'")
      refused("Tenant fleet's root is written: its project's row can't hold it.")
    end

    it "refuses once a mapped tenant has been deleted and created again under its name" do
      migration.migrate(:down)
      tenant!("fleet")
      migration.migrate(:up)
      sql("DELETE FROM tenants WHERE key = 'fleet'")
      new_tenant_row("fleet")
      refused("Tenant fleet was created since the rename: a project can't hold it.")
      sql("DELETE FROM tenants WHERE key = 'fleet'") # deleted and not made again: down goes, with no tenant for fleet
      migration.migrate(:down)
      expect(value("SELECT count(*) FROM tenants")).to eq(0)
    end
  end
end
