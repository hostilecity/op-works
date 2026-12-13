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
    get "second-factor/setup", action: :setup, as: :setup_second_factor
    post "second-factor/setup", action: :enrol
    post "second-factor/verify", action: :verify, as: :verify_second_factor
    get "recovery-codes/new", action: :new_recovery_codes, as: :new_recovery_codes
    post "recovery-codes", action: :create_recovery_codes, as: :recovery_codes
  end

  root "pages#overview"
  # Instances (P1-IMPORT, FR-1.2): every VM in each project's root, as its latest plan saw it. Refresh starts the plans.
  # Request a VM (P2-REQUEST, mockup request.html), before instances/:id so "request" is never read as an id.
  get "instances/request" => "vm_requests#new", as: :new_vm_request
  post "instances/request" => "vm_requests#create", as: :vm_request
  resources :instances, only: %i[index show] do
    post :refresh, on: :collection
    # Resize and Retire (P2-RESIZE-RETIRE): each opens a change request.
    post :resize, on: :member
    post :retire, on: :member
    post :move, on: :member
    post :check_services, on: :member
    post :change_services, on: :member
    post :change_backups, on: :member
    post :check_backups, on: :member
    post :test_restore, on: :member
    post :restore, on: :member
    get :sizes, on: :member
    post :change_access, on: :member
  end
  # Projects (PROJECT-PAGES, FR-6.7, FR-S.7; mockups projects.html, project*.html): each project in config/console.yml
  # with its tenant, and a page per project, with tabs, where a VM request starts. An unknown name is a 404.
  # Create tenant (ACCESS-SEGMENTS, mockup tenant-new.html) comes before the project's page, so it is never a name.
  get "projects/tenant/new" => "tenants#new", as: :new_tenant
  post "projects/tenant" => "tenants#create", as: :tenants
  resources :projects, only: %i[index show], param: :name
  # The tenant's old temporary page (ACCESS-SEGMENTS part 5) goes to its card on the project's page.
  get "projects/:project/tenant" => "tenants#show", as: :project_tenant
  # The assignment's hand step (ADR 0021 section 5's fallback): the owner's identifier checked (verify), or Try again.
  post "projects/:project/tenant/assign" => "tenants#assign", as: :assign_project_tenant
  # A tenant's deletion (ACCESS-SEGMENTS part 5): Delete, Cancel, Clear or Continue deleting, on the project's page.
  post "projects/:project/tenant/delete" => "tenants#destroy", as: :delete_project_tenant
  post "projects/:project/tenant/unassigned" => "tenants#unassigned", as: :unassigned_project_tenant
  # Images (P3-BUILD): the weekly builds; Build now is a POST to the list.
  resources :images, only: %i[index show create] do
    # Approve and promote (P3-PROMOTE, FR-3.3): a second factor, then the default for new requests.
    post :promote, on: :member
  end
  get "services" => "services#index"
  # Sync now (ACCESS-EGRESS): a read of OPNsense's aliases on the worker.
  post "access/aliases/sync" => "instances#sync_aliases", as: :sync_aliases
  get "backups" => "pages#backups"
  # Activity: runs, newest first (P1-RUNS; filters arrive with P1-OVERVIEW), and each run's page with its live log.
  get "activity" => "runs#index"
  resources :runs, only: :show
  # A change's plan and approval (P2-APPROVE-APPLY, mockup run.html): approve needs a fresh second factor.
  resources :change_requests, only: :show, path: "changes" do
    member do
      post :approve
      post :reject
      post :plan_again
      # fleet-cmdb (ADR 0015): a new token for a requested VM, and retiring a retired VM's host again.
      post :request_token
      post :retire_fleet_host
    end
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
    # Settings → Fleet agent (FR-1.5, mockup fleet-agent.html): the version new VMs install; proposing one opens a change.
    get "fleet-agent" => "fleet_agents#show", as: :fleet_agent
    post "fleet-agent" => "fleet_agents#create"
    # Settings → Service secrets (P4-INSTALL, AC-4.3): values a service's secret inputs name, sealed to the worker.
    resources :service_secrets, path: "service-secrets", only: %i[index create destroy], param: :name, constraints: { name: /[A-Z][A-Z0-9_]{0,62}/ }
  end
end
