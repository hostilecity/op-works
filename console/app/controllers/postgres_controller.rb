# The PostgreSQL tab's runs (SERVICE-TABS-POSTGRES; mockups services-v3-postgres*.html). Each is a worker run with typed
# parameters, in Activity with who started it (ADR 0003): Refresh reads the server again (read-only, no confirmation);
# Back up now starts the method's backup unit once (no confirmation: it only adds a backup); VACUUM ANALYZE, reindex and
# end session are confirmed in their dialogs and name only what the last read listed; the minor upgrade needs a
# second factor (FR-S.2). Each lands back on the tab, with a dialog saying which run it started.
class PostgresController < ApplicationController
  before_action :load_instance
  before_action :refuse_console_upgrade, only: :upgrade # before it asks for a code
  require_second_factor "upgrade_postgres", only: :upgrade, words: -> { "upgrade PostgreSQL on #{@instance.name}" }, button: "Upgrade",
                        back: -> { instance_path(@instance, tab: "postgres", dialog: "upgrade") }

  def refresh
    return back(alert: "Set up Instance access in Settings, Integrations first.") unless Integration.for("vm_access").set_up?
    return back(alert: "#{@instance.name} has no PostgreSQL on main to read.") unless postgres?

    run = Runs.read_postgres!(tenant: @instance.tenant, name: @instance.name, actor: Current.operator)
    back(notice: run ? "Reading #{@instance.name}'s PostgreSQL: run ##{run.id}." : "A read of #{@instance.name}'s PostgreSQL is already on its way.")
  end

  def back_up_now
    unless Integration.for("vm_access").set_up? && Integration.for("backup_bucket").set_up?
      return back(alert: "Set up Instance access and the Backup bucket in Settings, Integrations first.", anchor: "backups")
    end
    return back(alert: "#{@instance.name} has no backup policy on main.", anchor: "backups") unless InstanceService.for(@instance)&.backup_policy?

    held = DataMoveHold.refusal(@instance.tenant, @instance.name) and return back(alert: "Nothing was backed up: #{held}", anchor: "backups")

    run = Runs.back_up_now!(tenant: @instance.tenant, name: @instance.name, actor: Current.operator)
    return back(dialog: "backup_busy", anchor: "backups") unless run

    back(dialog: "backup_started", run: run.id, anchor: "backups")
  rescue Runs::Rebooting => e
    back(alert: e.message, anchor: "backups")
  end

  def maintain
    return back(alert: "Set up Instance access in Settings, Integrations first.") unless Integration.for("vm_access").set_up?

    form = params[:maintenance].is_a?(ActionController::Parameters) ? params[:maintenance].permit(:action, :database, :schema, :table, :index, :pid, :started, :scope).to_h : {}
    parameters = maintenance_parameters(form)
    return back(alert: "Nothing was run: #{RebuildRequest.busy_refusal(@instance)}") if RebuildRequest.busy_refusal(@instance) # VOLUME-REBUILD
    refusal = DataMoveHold.refusal(@instance.tenant, @instance.name, stopped: true) || Runs::PostgresMaintenanceJob.refusal(PostgresRead.for(@instance), parameters.transform_keys(&:to_s).merge("pid" => parameters[:pid].to_i, "started" => parameters[:started].to_i))
    return back(alert: "Nothing was run: #{refusal}") if refusal

    run = Runs.start!(job_type: "postgres_maintenance", parameters:, actor: Current.operator)
    back(run: run.id, anchor: "hygiene")
  rescue Runs::Refused => e
    back(alert: "Nothing was run: #{e.errors.map { |field, message| "#{field} #{message}" }.to_sentence}.")
  end

  def upgrade
    return back(alert: "Set up Instance access in Settings, Integrations first.") unless Integration.for("vm_access").set_up?

    refusal = Runs::PostgresUpgradeJob.refusal(@instance)
    return back(alert: "Nothing was upgraded: #{refusal}") if refusal

    run = Runs.upgrade_postgres!(tenant: @instance.tenant, name: @instance.name, actor: Current.operator)
    return back(alert: "An upgrade of #{@instance.name}'s PostgreSQL is already on its way.") unless run

    back(run: run.id)
  end

  private

  def load_instance = @instance = Instance.current.find(params[:id])

  def refuse_console_upgrade
    back(alert: "Nothing was upgraded: #{Runs::PostgresUpgradeJob.refusal(@instance)}") if MoveRequest.console_vm?(@instance)
  end

  def postgres? = InstanceService.for(@instance)&.services.to_h.key?("postgres")

  # The dialog's fields as the job's parameters. scope: the table or the whole database (VACUUM), the index or its
  # table (reindex).
  def maintenance_parameters(form)
    base = { tenant: @instance.tenant, instance: @instance.name, action: form["action"].to_s, database: form["database"].to_s }
    case form["action"]
    when "vacuum" then base.merge(schema: form["schema"].presence, table: (form["table"].presence unless form["scope"] == "database"))
    when "reindex" then base.merge(schema: form["schema"].presence, **(form["scope"] == "table" ? { table: form["table"].presence } : { index: form["index"].presence }))
    else base.merge(pid: form["pid"].presence, started: form["started"].presence)
    end.compact
  end

  def back(anchor: nil, alert: nil, notice: nil, **query)
    redirect_to instance_path(@instance, tab: "postgres", **query, anchor:), alert:, notice:
  end
end
