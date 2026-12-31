# Instances (P1-IMPORT, FR-1.2; mockup instances.html): every VM in each tenant's Terraform root, as the root's latest
# plan saw it in git, state and vSphere. Refresh starts a read-only plan of each tenant's root (or the one the list's
# Tenant select names) that isn't already planning; the page reloads when a plan ends (Runs::InstanceSync).
class InstancesController < ApplicationController
  include ConfirmsName
  include RefusesUnknownTenant
  include ShowsTenantPage
  include ShowsMadePassword

  before_action -> { refuse_unknown_tenant(instances_path) }
  before_action :load_instance, only: %i[show choose_system rename resize retire rebuild rebuild_volumes move move_rail reboot check_reboot stop start check_power check_services install_service edit_service remove_service install_services check_approve_services expose unexpose change_backups sizes check_backups refresh_tunnel tunnel_route put_online who_uses_postgres maintenance test_restore restore refresh_runner refresh_repositories restart_runner restart_services refresh_docker prune_docker container_logs]
  before_action -> { response.headers["Cache-Control"] = "no-store" }, only: %i[show choose_system rename resize retire rebuild move move_rail restore]
  before_action :refuse_console_replace, only: :restore # before it asks for a name or a code
  before_action :read_restore_time, only: :restore # the same: what is confirmed is a moment
  before_action :refuse_restore_time, only: :restore # the same
  # Replacing a database (SERVICE-TABS-POSTGRES, FR-5.4): its name typed, checked before the code so a wrong name doesn't
  # spend one, then a new code.
  before_action :confirm_replaced_name, only: :restore, if: :replace_confirmed?
  require_second_factor "replace_database", only: :restore, if: :replace_confirmed?, words: -> { "replace database #{restore_form['database'].to_s.strip} on #{@instance.name}" },
                        button: -> { "Replace #{restore_form['database'].to_s.strip}" }, back: -> { instance_path(@instance, tab: "postgres", anchor: "backups") },
                        carry: [ ConfirmsName::PARAM, restore: %i[database from time zone mode step] ]
  # Rebuild (VOLUME-REBUILD): skipping the instance's backup takes a second factor and is audited (ADR 0017).
  require_second_factor "skip_rebuild_backup", only: :rebuild, if: :skip_rebuild_backup?, words: -> { "rebuild #{@instance.name} without a backup" }, button: "Rebuild",
                        back: -> { instance_path(@instance, tab: "settings", anchor: "rebuild_heading") }, carry: [ ConfirmsName::PARAM, :skip_backup, confirmed_data: [] ]
  # Reboot (INSTANCE-REBOOT): what stops it is said before a code is asked for, so none is spent on it, and checked again
  # under its root's lock.
  before_action :refuse_stopped_reboot, only: :reboot
  require_second_factor "reboot_instance", only: :reboot, words: -> { "reboot #{@instance.name}" }, button: "Reboot", back: -> { instance_path(@instance, tab: helpers.instance_tab) }, carry: %i[tab]

  # Stop and Start (INSTANCE-POWER): the same.
  before_action :refuse_stopped_power, only: %i[stop start]
  require_second_factor "stop_instance", only: :stop, words: -> { "stop #{@instance.name}" }, button: "Stop", back: -> { instance_path(@instance, tab: helpers.instance_tab) }, carry: %i[tab]
  require_second_factor "start_instance", only: :start, words: -> { "start #{@instance.name}" }, button: "Start", back: -> { instance_path(@instance, tab: helpers.instance_tab) }, carry: %i[tab]

  # Maintenance (INSTANCE-MAINTENANCE): the same.
  before_action :refuse_stopped_maintenance, only: :maintenance
  require_second_factor "change_maintenance", only: :maintenance, words: -> { @maintenance.change? ? "change what visitors to #{@maintenance.name} get" : "turn #{@maintenance.turn} maintenance for #{@maintenance.name}" },
                        button: -> { @maintenance.change? ? "Change" : "Turn #{@maintenance.turn}" }, back: -> { instance_path(@instance, tab: helpers.instance_tab) }, carry: [ :tab, :turn, :app, :change, { maintenance: %i[answer code json] } ]

  # An install that makes PostgreSQL's password saves a secret (MADE-PASSWORD), which asks for a code as Settings does. Not one
  # that is refused anyway.
  require_second_factor ShowsMadePassword::PURPOSE, only: :install_service, if: -> { requested_install.makes_password? && requested_install.valid? }, words: -> { "make a password for PostgreSQL" },
                        button: "Install", back: -> { instance_path(@instance, tab: "services") }, carry: [ services_request: {} ]

  # The list (NEW-LOOK, mockup instances-v3.html): the most pressing status first, then name, unless a head sorts it. The
  # filters are query parameters, so a filtered list can be linked.
  POWER = %w[on off].freeze
  SORTS = {
    "name" => ->(row) { [ row.instance.name ] },
    "status" => ->(row) { [ row.status.rank ] },
    # An instance without a known size sorts as smallest, as a whole (its cell shows "—").
    "size" => ->(row) { row.instance.size ? [ row.instance.num_cpus.to_i, row.instance.memory_mb.to_i, row.instance.disk_gb.to_i ] : [ -1, -1, -1 ] }
  }.freeze

  # A container's logs (SERVICE-TABS-DOCKER): whether they ask for a code is config/console.yml's container_logs_code.
  require_second_factor "show_container_logs", only: :container_logs, if: -> { ContainerLogs.asks_code? }, words: -> { "see #{params[:container].to_s.first(128)}'s logs on #{@instance.name}" },
                        button: "Show logs", back: -> { instance_path(@instance, tab: "docker") }, carry: %i[container lines]

  # show=stopped is an older address, and the bell's, for the ones that are off. show=attention and image=older have no
  # filter on the page (owner, 2026-12-30): the bell, Overview and Images link to them, and Clear ends them.
  def index
    tenant = helpers.tenant_filter
    instances = Instance.current.in_tenant(tenant).to_a
    keys = roots
    plans = Run.where(job_type: "plan", state: %w[queued running], root: keys).pluck(:root, :state)
    @planning = plans.map(&:first).uniq.sort
    # Refresh is off while one is read, or all are to be: not for one that only waits its turn, as the others can be read.
    @reading = plans.any? { _2 == "running" } || (@planning.any? && (keys - @planning).empty?)
    @filters = { tenant:, q: params[:q].to_s.strip.first(100).presence, os: params[:os].presence_in(helpers.instance_os_options.map(&:last)),
                 power: params[:show] == "stopped" ? "off" : params[:power].presence_in(POWER), show: ("attention" if params[:show] == "attention"), image: ("older" if params[:image] == "older"), sort: params[:sort].presence_in(SORTS.keys) }
    @filters[:dir] = "desc" if params[:dir] == "desc"
    all = InstancesList.new(helpers.instance_rows(instances, planning: @planning)).rows
    @total, @tenants_total = all.size, instances.map(&:tenant).uniq.size
    found = all.select { matches?(_1.instance) }
    @counts = { nil => found.size, "on" => found.count(&:running?), "off" => found.count(&:stopped?) }
    found = found.select { @filters[:power] == "on" ? _1.running? : _1.stopped? } if @filters[:power]
    found = found.select { _1.status.needs_you? } if @filters[:show]
    @rows = sorted(@filters[:image] ? found.select { helpers.older_image?(_1.instance) } : found)
    @images = Image.where(ova_path: @rows.filter_map { _1.instance.ovf_path }.uniq).index_by(&:ova_path)
  end

  # One instance (P1-DRIFT, mockup instance.html): its drift between git, state and vSphere, and its details. The Backups
  # tab is part of PostgreSQL's now (SERVICES-MARKETPLACE): its old address lands there.
  def show
    redirect_to instance_path(@instance, tab: "postgres", anchor: "backups") if params[:tab] == "backups"
  end

  # Install, Edit and Remove on the Services tab and a service's tab (SERVICES-MARKETPLACE, P4-INSTALL, FR-4.2): each opens
  # a change that writes the instance's services file, checked by Ansible before approval and applied by Ansible after the
  # merge. A refused one shows its dialog again, with the reason.
  def install_service = submit_service(requested_install, tab: "services", dialog: :install, code_passed: password_code_passed?)

  def edit_service
    form = service_form
    submit_service(ServicesRequest.edit(instance: @instance, service: form[:service], inputs: form[:inputs]), tab: form[:service], dialog: :edit)
  end

  # Remove asks for the VM's name when the service has parts that stop with it (PostgreSQL's backups), or when it really
  # uninstalls (the fleet agent, FLEET-AGENT-SERVICE, whose host is retired in Fleet Security too), but the GitHub runner's
  # (RUNNER-REGISTRATION-SCOPE, as its mockup has it), whose runners are deregistered, not the instance. The fleet agent has no tab:
  # its dialog is on the Services tab.
  def remove_service
    request = ServicesRequest.remove(instance: @instance, service: service_form[:service])
    tab = request.entry && !request.entry.tab? ? "services" : request.service
    if request.entry && (request.catalog.parts_of(request.service).any? || (request.entry.uninstalls? && !request.entry.runner?)) && !name_confirmed?(@instance.name)
      show_service_dialog(request, tab:, dialog: :remove)
      return refuse_unconfirmed_name(@instance.name, action: :show)
    end
    submit_service(request, tab:, dialog: :remove)
  end

  # Retry a requested VM's first install of its services (SERVICES-MARKETPLACE): only while that install is what failed
  # last and no services change has been applied since. Otherwise Edit settings opens a services change, which Ansible
  # checks and the owner approves like any other.
  def install_services
    back = instance_path(@instance, tab: "services")
    return redirect_to(back, alert: "Set up Instance access in Settings, Integrations first.") unless Integration.for("vm_access").set_up?

    marketplace = ServiceMarketplace.new(@instance)
    unless marketplace.retry_install?
      return redirect_to(back, alert: "There is no failed first install of #{@instance.name}'s services to retry: " \
                                      "#{marketplace.check_and_approve? ? 'press Check and approve.' : 'change its settings instead.'}")
    end

    run = Runs.install_services!(change: marketplace.request_change, actor: Current.operator)
    redirect_to back, notice: run ? "Installing #{@instance.name}'s services again." : "An install of #{@instance.name}'s services is already on its way."
  end

  # Check and approve (SERVICES-CHECK-APPROVE): only where the Services tab offers it (ServiceMarketplace#check_and_approve?),
  # opens a services change that checks main's services file and Ansible roles as they are now; its page shows the check, approved with a second factor, and its apply runs Ansible from main.
  def check_approve_services
    unless ServiceMarketplace.new(@instance).check_and_approve?
      return redirect_to(instance_path(@instance, tab: "services"), alert: "Nothing was opened. Check and approve is for a failed install Retry can't run, or an instance whose services drifted: " \
                                                                          "#{@instance.name} needs neither now.")
    end

    form = ServicesMainCheck.new(instance: @instance)
    change = form.submit!(actor: Current.operator)
    return redirect_to(instance_path(@instance, tab: "services"), alert: "Nothing was opened. #{form.errors.full_messages.to_sentence}") unless change

    redirect_to change_request_path(change), notice: "Checking #{@instance.name}'s services. It needs your approval once it is ready."
  end

  # Backup policy (P5-POLICIES, FR-5.1): the backup_agent service's inputs, opened as a services change.
  def change_backups
    form = params[:backup_policy].is_a?(ActionController::Parameters) ? params[:backup_policy] : ActionController::Parameters.new
    @backup_policy = BackupPolicy.new(instance: @instance, params: form.permit(:backup_method, :databases, :interval, :at, :zone, :keep_full, :restore_tables).to_h)
    change = @backup_policy.submit!(actor: Current.operator)
    return render(:show, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Changing #{@instance.name}'s backups. It needs your approval once it is ready."
  end

  # Who uses its PostgreSQL (POSTGRES-LISTEN): one change of its services file, with its port and what that opens or closes.
  def who_uses_postgres
    form = params[:postgres_use].is_a?(ActionController::Parameters) ? params[:postgres_use] : ActionController::Parameters.new
    return redirect_to(instance_path(@instance, tab: "postgres", dialog: "who"), alert: "Choose who uses it.") unless [ "", PostgresUse::OTHERS ].include?(form[:to])

    @postgres_use = PostgresUse.new(instance: @instance, to: form[:to])
    change = @postgres_use.submit!(actor: Current.operator)
    return render(:show, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Changing who uses PostgreSQL on #{@instance.name}. It needs your approval once it is ready."
  end

  # Check backups now and Test a restore now (P5-RUNS, FR-5.4): read-only, and a scratch restore on the VM.
  def check_backups = start_backup_run(:check_backups!)

  def test_restore = start_backup_run(:test_restore!)

  # Restore (P5-RUNS, FR-5.4; SERVICE-TABS-POSTGRES, mockup services-v3-postgres-restore.html): a database into a new
  # one beside it, never over one that exists, in one step. Replace is two: step 1 posts here and gets step 2, which asks
  # for the database's name and a new authenticator code, then starts the run.
  def restore
    form = restore_form
    parameters = { tenant: @instance.tenant, instance: @instance.name, database: form["database"].to_s.strip, into: form["into"].to_s.strip.presence,
                   time: @restore_to&.utc&.strftime(RestoreTime::FORMAT), mode: ("replace" if form["mode"] == "replace") }.compact
    parameters.delete(:into) if parameters[:mode]
    return redirect_to(instance_path(@instance, tab: "postgres", anchor: "backups"), alert: "Set up Instance access and the Backup bucket in Settings, Integrations first.") unless Integration.for("vm_access").set_up? && Integration.for("backup_bucket").set_up?

    row = InstanceService.for(@instance)
    policy = row&.services&.dig("backup_agent") if row&.backup_policy?
    return redirect_to(instance_path(@instance, tab: "postgres", anchor: "backups"), alert: "#{@instance.name} has no backups set up.") unless policy.is_a?(Hash)
    # VOLUME-REBUILD: not while a rebuild holds the instance, which would back it up, shut it down or replace it.
    if (busy = RebuildRequest.busy_refusal(@instance) || DataMoveHold.refusal(@instance.tenant, @instance.name, stopped: true))
      return redirect_to(instance_path(@instance, tab: "postgres", anchor: "backups"), alert: "Nothing was restored: #{busy}")
    end
    unless Array(policy["databases"]).include?(parameters[:database])
      return redirect_to(instance_path(@instance, tab: "postgres", anchor: "backups"), alert: "Nothing was restored: #{parameters[:database].presence || 'no database'} isn't one the policy backs up.")
    end

    if parameters[:mode] && !replace_confirmed?
      _, errors = Runs::RestoreJob.parameter_schema.validate(parameters)
      raise Runs::Refused, errors if errors.any?

      return show_restore_step(form.merge("time" => @restore_to && RestoreTime.exact_text(@restore_to)))
    end

    run = if parameters[:mode] then Runs.replace_database!(name: @instance.name, actor: Current.operator, **parameters.except(:instance))
    else Runs.start!(job_type: "restore", parameters:, actor: Current.operator)
    end
    return redirect_to(instance_path(@instance, tab: "postgres", anchor: "backups"), alert: "Nothing was replaced: a restore on #{@instance.name} is already on its way.") unless run

    as_at = " as at #{helpers.exact_moment_words(@restore_to, zone: TimeZones[form['zone']] || Current.zone)}" if @restore_to
    redirect_to run_path(run), notice: parameters[:mode] ? "Replacing #{parameters[:database]} on #{@instance.name} with its backup#{as_at}." : "Restoring #{parameters[:database]} into #{parameters[:into] || "#{parameters[:database]}_restored"} on #{@instance.name}#{as_at}."
  rescue Runs::Refused => e
    redirect_to instance_path(@instance, tab: "postgres", anchor: "backups"), alert: "Nothing was restored: #{e.errors.map { |field, message| "#{field} #{message}" }.to_sentence}."
  end

  # An instance's samples as CSV (P5-SIZES): every sample in the window, from the PostgreSQL tab's Databases section.
  def sizes
    rows = SizeSample.for_instance(@instance.tenant, @instance.name).where(taken_at: (Time.current - SizeSample::WINDOW)..).order(:taken_at, :kind, :subject)
    send_data SizeSample.csv(rows), type: "text/csv", filename: "#{@instance.name}-sizes.csv"
  end

  # Expose port and Remove (ACCESS-PORTS, FR-6.2; mockups access-v4-expose.html, access-v4-vm-states.html): saved at once
  # in the console's database, audited, with no change, but where it opens the port to another rail, which is one (ExposeRequest); a refused one shows its dialog again on the Overview.
  def expose = exposure_change("expose", "Exposed %s on #{@instance.name}. It changes no rule: add it to a rule on #{@instance.name}'s tenant's Network tab.")

  def unexpose = exposure_change("remove", "%s is no longer exposed on #{@instance.name}.")

  # Sync now (ACCESS-EGRESS): reads OPNsense's aliases on the worker, read-only.
  def sync_aliases
    tenant = params[:tenant_key].present? ? Tenant.current.find_by(key: params[:tenant_key].to_s) : nil
    back = reach_part_path || (tenant && helpers.tenant_page_path(tenant, tab: "access")) || instances_path
    return redirect_to(back, alert: "Set up OPNsense in Settings, Integrations first.") unless Integration.for("opnsense").set_up?

    Runs.sync_aliases!(actor: Current.operator)
    redirect_to back
  end

  # Refresh in the runner's dialog (RUNNER-REGISTRATION-SCOPE): reads the GitHub App's repositories on the worker, read-only. Its answer is
  # that part of the dialog, so what was typed beside it stays.
  def refresh_repositories
    back = params[:edit].present? ? { tab: ServiceCatalog::RUNNER, edit: ServiceCatalog::RUNNER } : { tab: "services", install: ServiceCatalog::RUNNER }
    Runs.read_repositories!(actor: Current.operator) if Integrations::GithubApp.ready?
    redirect_to instance_path(@instance, **back)
  end

  # Check now (P4-INSTALL, AC-4.2): an Ansible check of the instance's services, which changes nothing.
  def check_services
    return redirect_to(instance_path(@instance, tab: "services"), alert: "Set up Instance access in Settings, Integrations first.") unless Integration.for("vm_access").set_up?
    return redirect_to(instance_path(@instance, tab: "services"), alert: "#{@instance.name} has no services to check.") unless InstanceService.for(@instance)&.any?

    Runs.check_services!(tenant: @instance.tenant, name: @instance.name, actor: Current.operator)
    redirect_to instance_path(@instance, tab: "services")
  end

  # Restart (MOVE-RESTARTS-SERVICES, FR-6.7; SERVICE-TABS-DOCKER), confirmed on the Docker tab, and as Retry on a failed
  # restart's page: Docker and its long-lived containers, or the one named. A worker run; the tab shows how it goes.
  def restart_services
    container = params[:container].presence
    return redirect_to(docker_tab, alert: "Set up the ESXi host in Settings, Integrations first.") unless Integration.for("vsphere").set_up?

    found = DockerRead.for(@instance)&.container(container) if container
    problem = if container && found.nil? then "That container isn't on #{@instance.name} now."
    elsif found && !DockerRequest.new(instance: @instance).restarts?(found) then "#{container} isn't running: a restart would start it."
    end
    start_docker_run(problem, "A restart on #{@instance.name} is already on its way.") { _1.restart!(actor: Current.operator, container:) }
  end

  def prune_docker = start_docker_run(nil, "A clean-up of #{@instance.name}'s images is already on its way.", prune: true) { _1.prune!(actor: Current.operator) }

  # A read, which changes nothing: the console's own instance too.
  def refresh_docker
    request = DockerRequest.new(instance: @instance)
    return redirect_to(docker_tab, alert: request.stop) if request.stop && !(request.console? && request.docker?)

    Runs.read_docker!(tenant: @instance.tenant, name: @instance.name, actor: Current.operator)
    redirect_to docker_tab
  end

  # A container's last lines, in the answer to this post alone (ContainerLogs): never cached, here or by the browser.
  def container_logs
    container = DockerRead.for(@instance)&.container(params[:container].to_s)
    return redirect_to(docker_tab, alert: "That container isn't on #{@instance.name} now.") unless container && DockerRequest.new(instance: @instance).docker?

    response.headers["Cache-Control"] = "no-store"
    @container_logs = ContainerLogs.read(instance: @instance, container: container.name, lines: ContainerLogs.lines(params[:lines]), actor: Current.operator)
    show_docker_logs
  end

  # The GitHub runner tab's Refresh and Restart runner (SERVICE-TABS-RUNNER, FR-4.2): a read of the runner, which changes
  # nothing, and a restart that waits for the current job to end, confirmed in its dialog. Each is a worker run.
  def refresh_runner = start_runner_run(:read_runner!)

  def restart_runner
    start_runner_run(:restart_runner!, "Restarting #{@instance.name}'s runners, each once its job ends.", "A restart of #{@instance.name}'s runners is already on its way.")
  end

  # The Tunnel tab's Refresh (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8): a read of cloudflared on the instance, which changes
  # nothing.
  def refresh_tunnel
    back = instance_path(@instance, tab: ServiceCatalog::TUNNEL)
    return redirect_to(back, alert: "Set up Instance access and GitHub in Settings, Integrations first.") unless Integration.for("vm_access").set_up? && Integrations::GithubApp.integration.set_up?
    return redirect_to(back, alert: "#{@instance.name} has no Cloudflare Tunnel.") unless InstanceService.for(@instance)&.services.to_h.key?(ServiceCatalog::TUNNEL)

    Runs.read_tunnel!(tenant: @instance.tenant, name: @instance.name, actor: Current.operator)
    redirect_to back
  end

  # A route's add, edit or remove on the Tunnel tab (CLOUDFLARE-TUNNEL-SERVICE; mockup services-v3-tunnel-route.html):
  # opens a change of the services file and, when a hostname comes or goes, the tunnel file. A hostname another route has
  # opens that route's Edit; any other refusal shows the dialog again, with the reason.
  def tunnel_route
    form = params[:tunnel_route].is_a?(ActionController::Parameters) ? params[:tunnel_route].permit(:operation, :hostname, :zone, :route, :vm, :port, :scheme).to_h : {}
    @tunnel_route = TunnelRoute.new(instance: @instance, operation: form["operation"], params: form.except("operation"))
    change = @tunnel_route.submit!(actor: Current.operator)
    return redirect_to(change_request_path(change), notice: "#{@tunnel_route.title}. It needs your approval once it is ready.") if change
    if @tunnel_route.duplicate?
      return redirect_to(instance_path(@instance, tab: ServiceCatalog::TUNNEL, route: "edit", hostname: @tunnel_route.hostname), alert: @tunnel_route.errors.full_messages.to_sentence)
    end

    params[:tab] = ServiceCatalog::TUNNEL
    params[:route] = @tunnel_route.operation.presence_in(TunnelRoute::OPERATIONS) || "add"
    params[:hostname] = @tunnel_route.hostname
    render(:show, status: :unprocessable_content)
  end

  # Puts what runs on the instance online (ONLINE-ONE-CHANGE; mockups online-*.html): its hostname, its sign-in, its tunnel and what has to be
  # allowed, in one change. A refused form shows its dialog again, with the reason.
  def put_online
    @online_request = OnlineRequest.new(instance: @instance, params: online_form)
    change = @online_request.submit!(actor: Current.operator)
    return redirect_to(change_request_path(change), notice: "Putting #{@online_request.hostname} online. It needs your approval once it is ready.") if change

    params[:dialog] = "online"
    render(:show, status: :unprocessable_content)
  end

  # Rename (INSTANCE-RENAME, FR-2.3; mockups settings-rename*.html): its name, its DNS name or both. A refused one opens
  # nothing and shows its dialog again, with the reason under its field.
  def rename
    form = params[:rename_request].is_a?(ActionController::Parameters) ? params[:rename_request].permit(:name, :dns_label, :dns_edited, :dns_shown) : {}
    @rename = RenameRequest.new(instance: @instance, name: form[:name].to_s, dns_label: form[:dns_label].to_s, dns_shown: (form[:dns_shown].to_s unless form[:dns_edited] == "1"))
    params[:dialog] = "rename"
    change = @rename.submit!(actor: Current.operator)
    return render(:show, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "#{ChangeTitle.new(change).doing}. It needs your approval once it is ready."
  end

  # Choose, or Change where it was said by hand, on the Settings tab's System line (UBI-REQUEST; mockups
  # ubi-unknown-choose.html, ubi-system-change.html): what an instance runs, where the console doesn't know it. Saved at once in the console's database, audited, with no change.
  def choose_system
    back = helpers.setting_card_path(@instance, :system)
    return redirect_to(back, notice: "#{@instance.name} runs #{ImageFamilies[@instance.family]}.") if @instance.choose_system!(params[:family].to_s, actor: Current.operator)
    return redirect_to(back, alert: "Nothing was saved: #{@instance.name} runs #{ImageFamilies[@instance.family]}.") unless @instance.system_choosable?
    return redirect_to(back, alert: "Nothing was saved: #{@instance.name} is being rebuilt. Try again after the rebuild.") if RebuildRequest.rebuild_refusal(@instance)

    @system_error = "Choose an operating system"
    params[:dialog] = "system"
    render(:show, status: :unprocessable_content)
  end

  # Resize (P2-RESIZE-RETIRE, FR-2.3; mockups instance.html card E, storage.html): vCPU and memory. A refused one,
  # by the host's capacity too, opens nothing and shows its dialog again, with the reason (SETTINGS-TAB).
  def resize
    @resize = ResizeRequest.new(instance: @instance, **resize_params.to_h.symbolize_keys)
    params[:dialog] = "resize"
    change = @resize.submit!(actor: Current.operator)
    return render(:show, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Resizing #{@instance.name}. It needs your approval once it is ready."
  end

  # Retire (P2-RESIZE-RETIRE, FR-2.3; mockup instance.html card F), once the name is typed.
  def retire
    @retire = RetireRequest.new(instance: @instance)
    params[:dialog] = "retire"
    return refuse_unconfirmed_name(@instance.name, action: :show) unless name_confirmed?(@instance.name)

    change = @retire.submit!(actor: Current.operator)
    return render(:show, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Retiring #{@instance.name}. It needs your approval once it is ready."
  end

  # Rebuild on the current image, volumes kept (VOLUME-REBUILD, FR-7.2; the Settings tab's Image card and its dialog, mockups settings-tab*.html; owner,
  # 2026-12-21). With a PostgreSQL backup on, Back up and rebuild starts the backup, which holds the instance, and the
  # worker opens the change once it succeeds; skipping it (a second factor) opens the change at once, as does Rebuild
  # without a backup. The instance's name, typed, confirms losing what is on its system disk, when anything is.
  def rebuild
    # The services the card listed as on the system disk: the change opens only if they are all there is (review of #359).
    confirmed = params[:confirmed_data].is_a?(Array) ? params[:confirmed_data] : []
    @rebuild = RebuildRequest.new(instance: @instance, confirm_name: params[ConfirmsName::PARAM], confirmed:)
    params[:dialog] = "rebuild" # a refused one shows its dialog again, with the reason
    back = instance_path(@instance, tab: "settings", anchor: "rebuild_heading")
    if @rebuild.backup? && !skip_rebuild_backup?
      run = @rebuild.back_up!(actor: Current.operator)
      return render(:show, status: :unprocessable_content) unless run

      return redirect_to(back, notice: "Rebuilding #{@instance.name}: it is backed up first.")
    end

    change = @rebuild.submit!(actor: Current.operator, skipped: skip_rebuild_backup?)
    return render(:show, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Rebuilding #{@instance.name}. It needs your approval once it is ready."
  end

  # A rebuild's volumes run again (VOLUME-REBUILD; review of #359): the failed run's Retry, or the Image card's when it
  # never started. It carries the rebuild, so that its first contact trusts the new SSH host key while the change marks
  # it, and its success installs the services again. Only this VM's latest rebuild, and only while it needs it.
  def rebuild_volumes
    back = instance_path(@instance, tab: "settings", anchor: "rebuild_heading")
    change = RebuildRequest.retry_change(@instance, params[:change_request])
    return redirect_to(back, alert: "There is no rebuild of #{@instance.name} whose volumes run is to be started again.") unless change
    if (open = ChangeRequest.open_volume_change(@instance.tenant, @instance.name))
      return redirect_to(back, alert: "Change ##{open.id} (#{open.title}) is open on #{@instance.name}: try again once it is done.")
    end

    run = Runs.mount_volumes!(tenant: @instance.tenant, name: @instance.name, actor: Current.operator, change:)
    return redirect_to(run_path(run), notice: "Checking #{@instance.name}'s volumes again after its rebuild.") if run

    redirect_to(back, alert: "The volumes step on #{@instance.name} is already running.")
  end

  # Reboot (INSTANCE-REBOOT, FR-2.5; mockups instance-reboot*.html): a clean restart of the guest by the worker, with no
  # change. Refused when something started since the dialog was opened, which then says so.
  def reboot
    return show_stopped_reboot unless @reboot.submit!(actor: Current.operator)

    redirect_to instance_path(@instance, tab: helpers.instance_tab)
  end

  # Check again: looks whether the last reboot is back, and restarts nothing. The page says how it goes.
  def check_reboot
    @reboot.check_again!(actor: Current.operator)
    redirect_to instance_path(@instance, tab: helpers.instance_tab)
  end

  # Stop and Start (INSTANCE-POWER, FR-2.5; mockups power-*.html): the guest shut down cleanly, or the instance turned on, by
  # the worker, with no change.
  def stop = turn_power("off")

  def start = turn_power("on")

  # Looks whether it stopped or started, and asks for nothing.
  def check_power
    power_request(params[:turn] == "on" ? "on" : "off").check_again!(actor: Current.operator)
    redirect_to instance_path(@instance, tab: helpers.instance_tab)
  end

  # Maintenance (INSTANCE-MAINTENANCE, FR-6.8; mockups instance-maintenance*.html): turned on or off by the worker, with no
  # change. From a tunnel's Routes it is another instance's (app), which may be retired. On is with what visitors get, which the
  # same form changes while it is on (MAINTENANCE-JSON).
  def maintenance
    return show_stopped_maintenance unless @maintenance.submit!(actor: Current.operator)

    redirect_to instance_path(@instance, tab: helpers.instance_tab)
  end

  # Move to another tenant (TENANT-MOVE, ADR 0023 point 5; mockup instance-move.html): one change across the target's,
  # the source's and the network project's roots, once a target is picked and the name typed (it restarts the VM and
  # changes its address).
  def move
    @move = MoveRequest.new(instance: @instance, target: move_target)
    params[:dialog] = "move"
    return refuse_unconfirmed_name(@instance.name, action: :show) unless name_confirmed?(@instance.name)

    change = @move.submit!(actor: Current.operator)
    return render(:show, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Moving #{@instance.name} to #{@move.target.name}. It needs your approval once it is ready."
  end

  # Move to another rail of its tenant (RAILS-MOVE, ADR 0026 section 9; mockup rails-move.html).
  def move_rail
    params[:dialog] = "rail_move"
    change = @rail_move.submit!(actor: Current.operator)
    return render(:show, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Moving #{@instance.name} to the #{@rail_move.to.posture} rail. It needs your approval once it is ready."
  end

  def refresh
    Runs.refresh_plans!(roots:, actor: Current.operator)
    instance = Instance.current.find_by(id: params[:instance_id]) if params[:instance_id]
    # Back where Refresh was pressed: an instance's page, Overview, or Instances, with the list's own Tenant filter.
    tenant = helpers.tenant_filter
    back = instances_path(tenant:)
    redirect_to (instance && instance_path(instance, tab: params[:tab].presence_in(helpers.instance_tabs))) || back
  end

  private

  helper_method def online_form
    form = params[:online].is_a?(ActionController::Parameters) ? params[:online] : ActionController::Parameters.new
    form.permit(:hostname, :zone, :port, :scheme, :tunnel, :sign_in, :allow, :list_name, :email, :session).to_h.merge({ "reach" => (ticked_reach(form) if form.key?(:reach)) }.compact)
  end

  # What was ticked and chosen of what a form's services can't reach yet (ServiceReach).
  def ticked_reach(form)
    return {} unless form[:reach].is_a?(ActionController::Parameters)

    form[:reach].to_unsafe_h.transform_values { _1.is_a?(Hash) ? _1.slice("on", "alias").select { |_, value| value.is_a?(String) } : {} }
  end

  # Sync now in a form that installs services (shared/_reach), which shows its part of the page again: an install's dialog, or the
  # Services step of a request of the operator's own.
  def reach_part_path
    if (instance = params[:install].present? && Instance.current.find_by(id: params[:instance_id])) then instance_path(instance, tab: "services", install: params[:install].to_s.first(63))
    elsif (instance = params[:online].present? && Instance.current.find_by(id: params[:instance_id])) then instance_path(instance, dialog: "online", online: { tunnel: params[:online].to_s.first(127) })
    elsif (draft = params[:draft_id].present? && InstanceDraft.find_by(id: params[:draft_id].to_s, operator: current_operator)) then vm_request_step_path(draft, "services")
    end
  end

  def refuse_stopped_reboot = @reboot.stop && show_stopped_reboot

  def refuse_console_replace
    refusal = Runs::RestoreJob.replace_refusal(@instance.tenant, @instance.name) if restore_form["mode"] == "replace"
    redirect_to(instance_path(@instance, tab: "postgres", anchor: "backups"), alert: "Nothing was replaced: #{refusal}") if refusal
  end

  # The moment the form's time is, once (RestoreTime). Replace's second step carries that moment: digits are never read there.
  def read_restore_time
    form = restore_form
    carried = form["step"] == "confirm" && form["time"].present?
    @restore_to = carried ? RestoreTime.exact(form["time"]) : RestoreTime.read(form["time"], form["zone"])
    raise RestoreTime::Refused, "the page didn't say which moment to go back to. Start again" if carried && @restore_to.nil?
  rescue RestoreTime::Refused => e
    redirect_to instance_path(@instance, tab: "postgres", anchor: "backups"), alert: "Nothing was restored: #{e.message}."
  end

  # "A point in time" without one is never the newest backup, nor is one that no backup had ended before, for which pgBackRest
  # would take the newest (BackupCheck#restores_from): Restore's dialog again, with why at its field.
  def refuse_restore_time
    form = restore_form
    @restore_time_error = restore_time_problem(form) or return

    params.merge!(tab: "postgres", dialog: "restore", database: form["database"], restore_time: @restore_to ? RestoreTime.exact_text(@restore_to) : form["time"], restore_mode: form["mode"], restore_into: form["into"])
    render :show, status: :unprocessable_content
  end

  def restore_time_problem(form)
    return ("Enter a time" if form["from"] == "time") unless @restore_to

    from = BackupCheck.restores_from(@instance.tenant, @instance.name)
    return "The oldest backup isn't known. Check backups first" unless from

    "This is before the oldest backup" if @restore_to < from
  end

  # The dialog again, with why.
  def show_stopped_reboot
    params[:dialog] = "reboot"
    render(:show, status: :unprocessable_content)
  end

  # The page's too (PowersHelper#power_request), with what its form was refused for.
  def power_request(turn) = (@power_requests ||= {})[turn] ||= PowerRequest.new(instance: @instance, turn:)

  def turn_power(turn)
    return show_stopped_power unless power_request(turn).submit!(actor: Current.operator)

    redirect_to instance_path(@instance, tab: helpers.instance_tab)
  end

  def refuse_stopped_power = power_request(action_name == "start" ? "on" : "off").stop && show_stopped_power

  # Stop's dialog again, with why. Start has none, so the page says it.
  def show_stopped_power
    return redirect_to(instance_path(@instance, tab: helpers.instance_tab), alert: "Not started. #{power_request('on').stop.message}") if action_name == "start"

    params[:dialog] = "stop"
    render(:show, status: :unprocessable_content)
  end

  # With no code asked for: what can't be done now, or can't be sent.
  def refuse_stopped_maintenance = (@maintenance.stop || @maintenance.mistyped?) && show_stopped_maintenance

  def show_stopped_maintenance
    params[:dialog] = "maintenance"
    render(:show, status: :unprocessable_content)
  end

  # The switch is about this instance, or about one that this one's tunnel routes to, from its Routes. A name that the
  # tunnel has nothing of, as its route went meanwhile, is refused, and never taken for this instance.
  def asked_maintenance
    app = params[:app].to_s.presence_in([ @instance.name, "" ]) ? @instance.name : params[:app].to_s
    given = params[:maintenance]
    sends = given.permit(:answer, :code, :json).then { { choice: _1[:answer], code: _1[:code], body: _1[:json] } } if given.is_a?(ActionController::Parameters)
    MaintenanceRequest.new(name: app, turn: params[:turn].to_s, from: (@instance unless app == @instance.name), sends:, change: params[:change].present?)
  end

  def matches?(instance)
    query = @filters[:q]&.downcase
    return false if query && [ instance.name, instance.tenant_label, instance.dns_name, instance.ipv4 ].none? { _1.to_s.downcase.include?(query) }

    case @filters[:os]
    when nil then true
    when "unknown" then ImageFamilies[instance.family].nil?
    else instance.family == @filters[:os]
    end
  end

  def sorted(rows)
    # Descending turns the chosen column round only: ties stay by name, then tenant, ascending.
    key = SORTS.fetch(@filters[:sort] || "status")
    sign = @filters[:dir] == "desc" ? -1 : 1
    rows.sort { |a, b| ((key.(a) <=> key.(b)) * sign).nonzero? || ([ a.instance.name, a.instance.tenant ] <=> [ b.instance.name, b.instance.tenant ]) }
  end

  # The restore dialog's fields; "from latest" leaves out a time typed before it was chosen.
  def restore_form
    form = params[:restore].is_a?(ActionController::Parameters) ? params[:restore].permit(:database, :into, :time, :zone, :mode, :step, :from).to_h : {}
    form["from"] == "latest" ? form.except("time") : form
  end

  def replace_confirmed? = restore_form["mode"] == "replace" && restore_form["step"] == "confirm"

  # Step 2 of Replace: the page again with its confirm dialog.
  def show_restore_step(form)
    @restore = form
    params[:tab] = "postgres"
    params[:dialog] = "restore_confirm"
    render(:show)
  end

  def skip_rebuild_backup? = params[:skip_backup] == "1" && RebuildRequest.backup?(@instance)

  def confirm_replaced_name
    database = restore_form["database"].to_s.strip
    return if name_confirmed?(database)

    @restore = restore_form
    params[:tab] = "postgres"
    params[:dialog] = "restore_confirm"
    refuse_unconfirmed_name(database.presence || "the database's name", action: :show)
  end

  # Its button says that it runs, one that was on its way already too (UnderWayHelper#work_button).
  def start_backup_run(starter)
    unless Integration.for("vm_access").set_up? && Integration.for("backup_bucket").set_up?
      return redirect_to(instance_path(@instance, tab: "postgres", anchor: "backups"), alert: "Set up Instance access and the Backup bucket in Settings, Integrations first.")
    end
    return redirect_to(instance_path(@instance, tab: "postgres", anchor: "backups"), alert: "#{@instance.name} has no backups set up.") unless InstanceService.for(@instance)&.backup_policy?

    # The check only reads.
    if starter != :check_backups! && (held = DataMoveHold.refusal(@instance.tenant, @instance.name, stopped: true))
      return redirect_to(instance_path(@instance, tab: "postgres", anchor: "backups"), alert: "Nothing was started: #{held}")
    end

    Runs.public_send(starter, tenant: @instance.tenant, name: @instance.name, actor: Current.operator)
    redirect_to instance_path(@instance, tab: "postgres", anchor: "backups")
  end

  # The dialog's fields: the service, its inputs and each dependency's ({ role => { input => text } }), and backups.
  # The logs dialog again, with what was read.
  def show_docker_logs
    params[:tab] = "docker"
    params[:dialog] = "logs"
    render(:show)
  end

  def docker_tab = instance_path(@instance, tab: "docker")

  def start_docker_run(problem, busy, prune: false)
    request = DockerRequest.new(instance: @instance)
    problem = request.stop(prune:) || problem
    return redirect_to(docker_tab, alert: problem) if problem

    redirect_to docker_tab, notice: (yield(request) ? nil : busy)
  end

  # started, busy: what to say of it, where no button does.
  def start_runner_run(starter, started = nil, busy = nil)
    back = instance_path(@instance, tab: "github_runner")
    return redirect_to(back, alert: "Set up Instance access and GitHub in Settings, Integrations first.") unless Integration.for("vm_access").set_up? && Integrations::GithubApp.integration.set_up?
    return redirect_to(back, alert: "#{@instance.name} has no GitHub runner.") unless InstanceService.for(@instance)&.services.to_h.key?("github_runner")

    run = Runs.public_send(starter, tenant: @instance.tenant, name: @instance.name, actor: Current.operator)
    redirect_to back, notice: run ? started : busy
  end

  def service_form
    form = params[:services_request].is_a?(ActionController::Parameters) ? params[:services_request] : ActionController::Parameters.new
    { service: form[:service].to_s, inputs: form[:inputs].is_a?(ActionController::Parameters) ? form[:inputs].permit!.to_h : {},
      backups: form[:backups].is_a?(ActionController::Parameters) ? form[:backups].permit(:method, :interval, :at, :zone).to_h : {},
      reach: ticked_reach(form) }
  end

  def requested_install
    @requested_install ||= service_form.then { |form| ServicesRequest.install(instance: @instance, service: form[:service], inputs: form[:inputs], backups: form[:backups], reach: form[:reach]) }
  end

  def submit_service(request, tab:, dialog:, code_passed: false)
    change = request.submit!(actor: Current.operator, code_passed:)
    return show_made_password(change, request.made_password) if change && request.made_password
    return redirect_to(change_request_path(change), notice: "#{request.operation_title}. It needs your approval once it is ready.") if change

    show_service_dialog(request, tab:, dialog:)
    render(:show, status: :unprocessable_content)
  end

  # The page again with the dialog open: on the Services tab for an install, on the service's tab otherwise.
  def show_service_dialog(request, tab:, dialog:)
    @services_request = request
    params[:tab] = tab
    params[dialog] = request.service
  end

  def exposure_change(operation, said)
    form = params[:expose_request].is_a?(ActionController::Parameters) ? params[:expose_request] : ActionController::Parameters.new
    @expose_attempt = ExposeRequest.new(instance: @instance, operation:, params: form.permit(:name, :ports, :protocol).to_h.merge(preset: params[:preset].to_s))
    exposure = @expose_attempt.submit!(actor: Current.operator)
    if exposure.is_a?(ChangeRequest)
      return redirect_to(change_request_path(exposure), notice: "#{operation == "expose" ? "Exposing" : "Closing"} #{exposure.exposure["name"]} on #{@instance.name}. It needs your approval once it is ready.")
    end
    return redirect_to(instance_path(@instance, anchor: "network_heading"), notice: format(said, exposure.name)) if exposure

    params[:tab] = "overview"
    params[:dialog] = operation == "expose" ? "expose" : "unexpose"
    render(:show, status: :unprocessable_content)
  end

  def load_instance
    @instance = Instance.current.find(params[:id])
    # A plan of its tenant on its way, such as the one an apply starts to read the VMs again (Runs::ApplyJob#refresh): the
    # page says it's updating, linking to it, until it ends (owner, 2026-12-14).
    @planning_run = Run.where(job_type: "plan", state: %w[queued running], root: @instance.tenant).order(:id).last
    @planning = @planning_run.present?
    @retire = RetireRequest.new(instance: @instance)
    @rebuild = RebuildRequest.new(instance: @instance)
    # Which tenant a move would go to is asked of each of them, so only where the Settings tab shows it.
    @move = MoveRequest.new(instance: @instance, target: (move_target if !request.get? || params[:tab] == "settings"))
    @rail_move = RailMoveRequest.new(instance: @instance, rail: (params[:rail] if params[:rail].is_a?(String)))
    @resize = default_resize
    @reboot = RebootRequest.new(instance: @instance)
    @maintenance = asked_maintenance
    @rename = default_rename
  end

  # The names it has, or those a rename that didn't start asked for (Retry).
  def default_rename
    failed = InstanceSettings.new(instance: @instance, rebuild: @rebuild).status(:rename) if params[:dialog] == "rename"
    return RenameRequest.new(instance: @instance) unless failed&.unchanged?

    RenameRequest.new(instance: @instance, name: failed.change.instance_name, dns_label: failed.change.dns_to.split(".").first)
  end

  # The move's target tenant (its key), from the Settings tab's select; by default the first that can be chosen.
  def move_target
    picked = params[:move_target]
    return picked if picked.is_a?(String) && picked.present?

    MoveRequest.new(instance: @instance).targets.find { _1.reason.nil? }&.key
  end

  # The resize form as it starts: the size it has, or the one a failed resize asked for (Retry), picked from the catalog
  # when one matches.
  def default_resize
    current = ResizeRequest.new(instance: @instance).current
    failed = InstanceSettings.new(instance: @instance, rebuild: @rebuild).status(:resize) if params[:dialog] == "resize"
    if failed&.unchanged?
      asked = failed.change.files.first["write"]
      current = { vcpus: asked["num_cpus"], memory_gb: asked["memory_mb"] / 1024 }
    end
    type = InstanceType.by_size.find { _1.vcpus == current[:vcpus] && _1.memory_gb == current[:memory_gb] }
    ResizeRequest.new(instance: @instance, size: type ? type.id.to_s : SizeFields::CUSTOM, vcpus: current[:vcpus],
                      memory_gb: current[:memory_gb].is_a?(Integer) ? current[:memory_gb] : nil)
  end

  def resize_params
    form = params[:resize_request].is_a?(ActionController::Parameters) ? params[:resize_request] : ActionController::Parameters.new
    form.permit(:size, :vcpus, :memory_gb, :disk_gb, :accept_warning) # a disk is refused: it grows on Disks (DisksController)
  end

  # Refresh's roots: the tenant the list's Tenant filter names, if its root is written, or every tenant's root that is.
  def roots = helpers.tenant_filter ? Tenants::Roots.refreshed & [ helpers.tenant_filter ] : Tenants::Roots.refreshed
end
