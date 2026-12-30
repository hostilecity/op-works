Rails.application.routes.draw do
  # Health check for the load balancer and deploys (NFR-3 extends it in P1-DEPLOY).
  get "up" => "rails/health#show", as: :rails_health_check
  # The console's health (P1-DEPLOY, NFR-3): database, worker heartbeat, newest image age, overdue backups.
  get "health" => "health#show", as: :health

  # The deploy's hooks (P1-DEPLOY): pause runs while two workers overlap, and resume them. Bearer token, no session.
  scope "deploy", controller: "deploys", as: "deploy" do
    post "pause"
    post "resume"
    get "status"
  end

  # Sign-in (P1-ACCESS, ADR 0006). Signed out, only these, the OAuth request phase (POST /auth/google_oauth2, handled
  # by OmniAuth) and /up answer; every other route sends the visitor here.
  get "sign_in" => "sessions#new", as: :sign_in
  get "auth/google_oauth2/callback" => "sessions#create", as: :auth_callback
  get "auth/failure" => "sessions#failure"
  delete "sign_out" => "sessions#destroy", as: :sign_out

  # Your account and second factor (mockup account.html). Setting up shows a key once, after a fresh Google sign-in;
  # moving to a new phone and new recovery codes each ask for a code first. No route removes a second factor: a lost
  # authenticator without recovery codes is reset on the console VM (bin/rails second_factor:reset).
  scope "account", controller: "second_factors" do
    get "", action: :show, as: :account
    patch "time-zone", action: :change_time_zone, as: :time_zone
    get "second-factor/setup", action: :setup, as: :setup_second_factor
    post "second-factor/setup", action: :enrol
    post "second-factor/verify", action: :verify, as: :verify_second_factor
    post "second-factor/ask-again", action: :ask_again, as: :ask_again_second_factor
    get "recovery-codes/new", action: :new_recovery_codes, as: :new_recovery_codes
    post "recovery-codes", action: :create_recovery_codes, as: :recovery_codes
  end

  root "pages#overview"
  # The top bar's search (FIND-ANYTHING, FR-S.6; mockups search-*.html): a page of its own, and the list under the box.
  get "search" => "searches#show", as: :search
  get "search/found" => "searches#found", as: :found
  # Instances (P1-IMPORT, FR-1.2): every VM in each tenant's root, as its latest plan saw it. Refresh starts the plans.
  # Request instance (P2-REQUEST; REQUEST-STEPS, mockups request-steps-*.html), before instances/:id so "request" is never
  # read as an id. Each request has its address, and each step a page. The first post is a page's from before the steps.
  get "instances/request" => "vm_requests#new", as: :new_vm_request
  post "instances/request" => "vm_requests#create", as: :vm_request
  # Its deploy key (DEPLOY-KEY-INSTANCE): the public half, made in the browser or pasted, or that it needs none.
  scope "instances/request/:id", controller: "deploy_keys", constraints: { id: /\h{8}-\h{4}-\h{4}-\h{4}-\h{12}/ } do
    post "deploy-key", action: :request_key, as: :request_deploy_key
    post "deploy-key/not-needed", action: :not_needed, as: :request_deploy_key_not_needed
  end
  scope "instances/request/:id/:step", controller: "vm_requests", constraints: { id: /\h{8}-\h{4}-\h{4}-\h{4}-\h{12}/, step: Regexp.union(%w[instance volumes services review]) } do
    get "", action: :show, as: :vm_request_step
    post "", action: :update
  end
  # Disks (VOLUME-DISKS, FR-7.1): every disk, and what unattached volumes can have done. An attached disk's changes are on
  # its instance's Disks tab (INSTANCE-DISKS-TAB); its addresses from before still take a form opened then.
  get "disks" => "disks#index", as: :disks
  post "disks/:id/grow" => "instance_disks#grow"
  post "disks/volumes" => "disks#volume", as: :disk_volume
  post "disks/volumes/:id/grow" => "disks#grow_volume", as: :grow_volume
  post "disks/volumes/:id/delete" => "disks#delete_volume", as: :delete_volume
  post "disks/:id/mount" => "disks#mount", as: :mount_volumes
  resources :instances, only: %i[index show] do
    post :refresh, on: :collection
    # Its name and DNS name (INSTANCE-RENAME): opens a change request.
    post :rename, on: :member
    # Its deploy key (DEPLOY-KEY-INSTANCE): one for an instance that is there opens a change request.
    member do
      post "deploy-key" => "deploy_keys#create", as: :deploy_key
      post "deploy-key/keep" => "deploy_keys#keep", as: :keep_deploy_key
      post "deploy-key/remove" => "deploy_keys#remove", as: :remove_deploy_key
      post "deploy-key/try-again" => "deploy_keys#try_again", as: :try_deploy_key_again
    end
    # The Disks tab (INSTANCE-DISKS-TAB): each opens a change request.
    member do
      post "disks/grow" => "instance_disks#grow", as: :grow_disk
      post "disks/move" => "instance_disks#move_data", as: :move_data
      post "disks/copies/:change_id/remove" => "instance_disks#remove_old_copy", as: :remove_old_copy
      post "disks/filesystem" => "instance_disks#grow_filesystem", as: :grow_filesystem
      post "disks/add" => "instance_disks#add", as: :add_volume
      post "disks/attach" => "instance_disks#attach", as: :attach_volume
      post "disks/:volume_id/grow" => "instance_disks#grow_volume", as: :grow_attached_volume
      post "disks/:volume_id/detach" => "instance_disks#detach", as: :detach_volume
    end
    # What it runs, for one the console doesn't know it of (UBI-REQUEST): saved at once.
    post :choose_system, on: :member
    # Resize and Retire (P2-RESIZE-RETIRE): each opens a change request.
    post :resize, on: :member
    post :retire, on: :member
    # Rebuild on the current image, volumes kept (VOLUME-REBUILD): its backup first, or a change at once.
    post :rebuild, on: :member
    # Its volumes run again, carrying the rebuild (the run page's Retry, or the card's).
    post :rebuild_volumes, on: :member
    post :move, on: :member
    post "move-rail" => "instances#move_rail", as: :move_rail, on: :member
    # Reboot (INSTANCE-REBOOT), a worker run with no change; and Check again, which only looks.
    post :reboot, on: :member
    post :check_reboot, on: :member
    # Put it back (APPLY-MAIN): a change of its whole tenant.
    post "put-back" => "put_back#instance", as: :put_back, on: :member
    # Stop and Start (INSTANCE-POWER), as Reboot; and Check again, which only looks.
    post :stop, on: :member
    post :start, on: :member
    post :check_power, on: :member
    post :check_services, on: :member
    # The Services tab's marketplace (SERVICES-MARKETPLACE): each opens a change of the VM's services file; install_services
    # retries a requested VM's first install.
    post :install_service, on: :member
    post :edit_service, on: :member
    post :remove_service, on: :member
    post :install_services, on: :member
    # Check and approve (SERVICES-CHECK-APPROVE): a services change of main's file as it is, checked, then approved.
    post :check_approve_services, on: :member
    post :change_backups, on: :member
    post :check_backups, on: :member
    post :test_restore, on: :member
    post :restore, on: :member
    # The PostgreSQL tab's runs (SERVICE-TABS-POSTGRES): its read, Back up now, maintenance and the minor upgrade.
    member do
      post "postgres/refresh" => "postgres#refresh", as: :refresh_postgres
      post "postgres/backup" => "postgres#back_up_now", as: :back_up_now
      post "postgres/maintain" => "postgres#maintain", as: :maintain_postgres
      post "postgres/who" => "instances#who_uses_postgres", as: :who_uses_postgres
      post "postgres/upgrade" => "postgres#upgrade", as: :upgrade_postgres
    end
    # An instance's size samples as CSV, from the PostgreSQL tab; Disks has every instance's.
    get :sizes, on: :member
    post :expose, on: :member
    post :unexpose, on: :member
    # Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE): its install from the Services tab and the Access Control tab's changes,
    # each opening a change; the allow lists are the console's, saved at once or by a change with no pull request.
    member do
      post "access-control/install" => "access_control#install", as: :install_access_control
      post "access-control/protect" => "access_control#protect", as: :protect_access_control
      post "access-control/policy" => "access_control#policy", as: :access_control_policy
      post "access-control/bypass" => "access_control#add_bypass", as: :add_access_bypass
      post "access-control/unbypass" => "access_control#remove_bypass", as: :remove_access_bypass
      post "access-control/unprotect" => "access_control#unprotect", as: :unprotect_access_control
      post "access-control/remove" => "access_control#remove", as: :remove_access_control
      post "access-control/lists" => "access_control#list", as: :access_list
      post "access-control/lists/empty" => "access_control#empty_list", as: :empty_access_list
    end
    # The GitHub runner tab (SERVICE-TABS-RUNNER): Refresh reads it; Restart runner restarts it once its job ends.
    post :refresh_runner, on: :member
    post :refresh_repositories, on: :member
    post :restart_runner, on: :member
    # The Docker tab (MOVE-RESTARTS-SERVICES, SERVICE-TABS-DOCKER): Docker and its long-lived containers restarted, or one of
    # them; its unused images removed; what it has read again; and a container's logs, in the answer alone.
    post :restart_services, on: :member
    post :prune_docker, on: :member
    post :refresh_docker, on: :member
    post :container_logs, on: :member
    # The Tunnel tab (CLOUDFLARE-TUNNEL-SERVICE): Refresh reads it; a route's add, edit or remove opens a change.
    post :refresh_tunnel, on: :member
    post :tunnel_route, on: :member
    post :put_online, on: :member # ONLINE-ONE-CHANGE
    post :maintenance, on: :member
  end
  # Tenants (PROJECT-PAGES, TENANT-RENAME, FR-6.7, FR-S.7; mockups tenants.html, tenant*.html): every tenant, new and
  # legacy, and a page per tenant, with tabs, where a VM request starts. A new tenant's page is /tenants/<name>, a legacy
  # one's /tenants/legacy/<name> (ADR 0023 point 7), so the two of one name never share a URL. An unknown name is a 404.
  # Create tenant (ACCESS-SEGMENTS, mockup tenant-new.html) comes before a tenant's page, so new is never read as a name.
  tenant_name = Tenants::Roots::NAME.source.delete_prefix("\\A").delete_suffix("\\z")
  get "tenants" => "tenants#index", as: :tenants
  get "tenants/new" => "tenant_networks#new", as: :new_tenant
  post "tenants" => "tenant_networks#create"
  get "tenants/legacy/:name" => "tenants#show", as: :legacy_tenant, defaults: { legacy: "1" }, constraints: { name: /#{tenant_name}/ }
  # A legacy tenant's Delete card (LEGACY-TENANT-DELETE): Delete, which opens the change deleting its root, and Check
  # again, a plan of its root that reads its state for the card.
  scope "tenants/legacy/:name", constraints: { name: /#{tenant_name}/ }, controller: "legacy_tenants" do
    post "delete", action: :destroy, as: :delete_legacy_tenant
    post "check", action: :check, as: :check_legacy_tenant
  end
  # Put it back (APPLY-MAIN), for a whole tenant.
  post "tenants/legacy/:name/put-back" => "put_back#tenant", as: :put_back_legacy_tenant, defaults: { legacy: "1" }, constraints: { name: /#{tenant_name}/ }
  post "tenants/:name/put-back" => "put_back#tenant", as: :put_back_tenant, constraints: { name: /#{tenant_name}/ }
  get "tenants/:name" => "tenants#show", as: :tenant, constraints: { name: /#{tenant_name}/ }
  # A new tenant's own actions, under its path (ACCESS-SEGMENTS part 5): the assignment's hand step (ADR 0021 section
  # 5's fallback: the owner's identifier checked, or Try again), and its deletion (Delete, Cancel, Clear or Continue).
  scope "tenants/:name", constraints: { name: /#{tenant_name}/ }, controller: "tenant_networks" do
    post "assign", action: :assign, as: :assign_tenant
    post "delete", action: :destroy, as: :delete_tenant
    post "root", action: :root, as: :write_tenant_root
    post "unassigned", action: :unassigned, as: :unassigned_tenant
    # Its rails (RAILS-ADD-DROP): one more, one that goes, and its interface unassigned by hand.
    post "rails", action: :add_rail, as: :tenant_rails
    post "rails/:rail/drop", action: :drop_rail, as: :drop_tenant_rail
    post "rails/:rail/unassigned", action: :rail_unassigned, as: :unassigned_tenant_rail
  end
  # A tenant's rules (ACCESS-PORTS): one change of its access file, and the move of its VMs' own files into it.
  scope "tenants/:name", constraints: { name: /#{tenant_name}/ }, controller: "tenant_access" do
    post "access", action: :change, as: :change_tenant_access
    post "access/migrate", action: :migrate, as: :migrate_tenant_access
  end
  # The old project paths (TENANT-RENAME), for bookmarks: each redirects (301) to its tenant's, keeping its query string.
  # Every old project was legacy, so a project's page is its legacy tenant's; its old tenant paths go to the tenant the
  # rename mapped it to, else to the legacy tenant. Their POST actions answer 410 Gone, with a link.
  get "projects" => "old_paths#tenants"
  get "projects/tenant/new" => "old_paths#new_tenant"
  post "projects/tenant" => "old_paths#gone"
  get "projects/:name/tenant" => "old_paths#network", constraints: { name: /#{tenant_name}/ }
  get "projects/:name/tenant/*rest" => "old_paths#network", constraints: { name: /#{tenant_name}/ }, format: false
  post "projects/:name/tenant/*rest" => "old_paths#gone", constraints: { name: /#{tenant_name}/ }, format: false
  get "projects/:name" => "old_paths#legacy", constraints: { name: /#{tenant_name}/ }
  # Images (P3-BUILD): the weekly builds; Build now is a POST to the list.
  resources :images, only: %i[index show create] do
    # Approve and promote (P3-PROMOTE, FR-3.3): a second factor, then the default for new requests.
    post :promote, on: :member
  end
  # Sync now (ACCESS-EGRESS): a read of OPNsense's aliases on the worker.
  post "access/aliases/sync" => "instances#sync_aliases", as: :sync_aliases
  # Activity (ACTIVITY-CHANGES): changes, newest first; the runs that belong to none, or every run; and each run's page
  # with its live log.
  get "activity" => "activity#changes"
  get "activity/other" => "activity#other", as: :other_activity
  resources :runs, only: :show
  # A change's plan and approval (P2-APPROVE-APPLY, mockup run.html): approve needs a second factor.
  resources :change_requests, only: :show, path: "changes" do
    member do
      post :approve
      post :reject
      # One that failed before anything was done, and isn't to be made again (UX-UNDER-WAY).
      post :dismiss
      post :plan_again
      # A Grow's instance the worker powered off and didn't power on again (VOLUME-DISKS part 3): its power is as wanted.
      post :power_checked
      # Fleet Security (ADR 0015): retiring a retired VM's host again, or the fleet agent's after its Remove (FLEET-AGENT-SERVICE).
      post :retire_fleet_host
      # A rename's last steps again (INSTANCE-RENAME): nothing is left to plan or approve.
      post :retry_rename
      # A move's ways on (TENANT-MOVE): Resume and Abandon need a second factor; Revert and the tidy change open changes.
      post :resume
      post :revert
      post :abandon
      post :tidy
    end
    # One step's own log lines, opened in place on the change's page (CHANGE-STEPS).
    resources :steps, only: :show, controller: "change_steps", constraints: { id: /[a-z_]+(?:-[a-z0-9_-]+)?/ }
  end
  # The append-only audit log (P1-AUDIT): read-only, so there is no other route for it.
  get "activity/audit" => "audit_events#index", as: :audit_log
  # Settings → Integrations (P1-INTEGRATIONS, mockup integrations.html): one per provider, edited in place. A credential is
  # write-only; testing starts an integration_check run on the worker.
  scope "settings" do
    resources :integrations, only: %i[index edit update], constraints: { id: Regexp.union(Integrations::Catalog.keys) } do
      post :test, on: :member
    end
    # Settings → Sizes and capacity (P2-SIZES, mockup sizes.html): the host's totals and the size catalog.
    get "sizes" => "sizes#show", as: :sizes
    patch "sizes/host" => "sizes#update", as: :host_capacity
    resources :instance_types, path: "sizes/types", only: %i[create update destroy]
    # Settings → Service secrets (P4-INSTALL, AC-4.3): values a service's secret inputs name, sealed to the worker.
    resources :service_secrets, path: "service-secrets", only: %i[index create destroy], param: :name, constraints: { name: /[A-Z][A-Z0-9_]{0,62}/ }
    # Settings → SSH keys (SSH-KEYS): who can sign in to the instances.
    get "ssh-keys" => "ssh_keys#index", as: :ssh_keys
    post "ssh-keys" => "ssh_keys#create"
    post "ssh-keys/:id/keep" => "ssh_keys#keep", as: :keep_ssh_key, constraints: { id: /\d+/ }
    post "ssh-keys/:id/try-again" => "ssh_keys#try_again", as: :try_ssh_key_again, constraints: { id: /\d+/ }
    post "ssh-keys/:id/rotate" => "ssh_keys#rotate", as: :rotate_ssh_key, constraints: { id: /\d+/ }
    post "ssh-keys/:id/remove" => "ssh_keys#remove", as: :remove_ssh_key, constraints: { id: /\d+/ }
    post "ssh-keys/console/rotate" => "ssh_keys#rotate_console", as: :rotate_console_key
    post "ssh-keys/console/finish" => "ssh_keys#finish_console", as: :finish_console_key
    post "ssh-keys/console/stop" => "ssh_keys#stop_console", as: :stop_console_key
    post "ssh-keys/console/remove-again" => "ssh_keys#remove_console_again", as: :remove_console_key_again
    post "ssh-keys/console/try-again" => "ssh_keys#try_console_again", as: :try_console_key_again
    post "ssh-keys/take-off-again" => "ssh_keys#take_off_again", as: :take_ssh_keys_off_again
    post "ssh-keys/read" => "ssh_keys#read", as: :read_ssh_keys
  end
end
