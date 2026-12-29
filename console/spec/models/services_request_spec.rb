require "rails_helper"

# Change an instance's services (P4-INSTALL, FR-4.2, FR-4.3): checked against the recorded catalog, proposed as a change.
RSpec.describe ServicesRequest do
  let(:operator) { create(:operator) }
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:instance) { Instance.create!(tenant: "legacy/shadetree", name: "stg-shadetree", address: "module.stg-shadetree", in_git: true, in_state: true) }
  let(:postgres) { { "app_user" => "shadetree", "app_databases" => "shadetree_staging, shadetree_staging_cache", "app_password" => "STG_DB_PASSWORD" } }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "a" * 40)
    ServiceSecret.put!(name: "STG_DB_PASSWORD", value: "staging-database-password", actor: operator)
  end

  def form(selected: { "docker" => "1", "postgres" => "1" }, inputs: { "postgres" => postgres }) = described_class.new(instance:, selected:, inputs:)

  def recorded(state: "generated", services: {}) = InstanceService.create!(tenant: "legacy/shadetree", name: "stg-shadetree", state:, services:, commit_sha: "a" * 40, synced_at: Time.current)

  it "parses typed inputs by type, and proposes a services change with the services file" do
    request = form
    expect(request.services).to eq("docker" => {}, "postgres" => { "app_user" => "shadetree", "app_databases" => %w[shadetree_staging shadetree_staging_cache], "app_password" => { "secret" => "STG_DB_PASSWORD" } })
    expect([ request.shown("postgres", "app_databases"), request.shown("postgres", "app_password"), request.shown("postgres", "app_user") ]).to eq([ "shadetree_staging, shadetree_staging_cache", "STG_DB_PASSWORD", "shadetree" ])
    expect(request.offered.map(&:name)).to include("docker", "postgres")
    change = request.submit!(actor: operator)
    expect(change).to have_attributes(kind: "services", root: "legacy/shadetree", target_path: "tf-config/projects/shadetree/instance_stg-shadetree.services.yml",
                                      instance_name: "stg-shadetree", title: "Services on stg-shadetree in shadetree (Legacy): docker, postgres")
    rendered = change.file_operations.sole.last
    expect(rendered).to be_a(Generated::ServicesFile::Rendered)
    expect(rendered.content).to eq(Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services: request.services, catalog:).content)
    expect(rendered.declarations).to eq([])
    expect(Run.last).to have_attributes(job_type: "service_propose", parameters: { "tenant" => "legacy/shadetree", "change_request" => change.id })
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).last.changeset).to include("services" => [ [], %w[docker postgres] ])
  end

  # VOLUME-DISKS part 3: a volume an open Delete deletes takes no service's path.
  it "refuses an input on a volume an open change deletes" do
    deleting = ChangeRequest.new(root: "legacy/shadetree", title: "Delete volume data", state: "waiting_for_approval", kind: "volume_delete", target_path: instance.instance_file,
                                 volume_path: "volumes/stg-shadetree/data.vmdk", files: [ { "write" => { "name" => "stg-shadetree" } } ], **ChangeRequest.requested_by(operator))
    deleting.save!(validate: false)
    request = form(inputs: { "postgres" => postgres.merge("app_user" => "/srv/data/pg") })
    expect(request).not_to be_valid
    expect(request.errors[:base]).to include("postgres's app_user is on /srv/data, which change ##{deleting.id} deletes")
    expect(form(inputs: { "postgres" => postgres.merge("app_user" => "/srv/database") }).tap(&:validate).errors[:base].grep(/deletes/)).to be_empty
  end

  it "parses the backup agent's choice, time and count inputs, keeping a count that isn't a number for the catalog to refuse (P5-AGENT)" do
    backup = { "method" => "pgbackrest", "databases" => "shadetree_staging", "interval" => "weekly", "at" => "02:30", "keep_full" => "6" }
    request = form(selected: { "docker" => "1", "postgres" => "1", "backup_agent" => "1" }, inputs: { "postgres" => postgres, "backup_agent" => backup })
    expect(request.services["backup_agent"]).to eq("method" => "pgbackrest", "databases" => [ "shadetree_staging" ], "interval" => "weekly", "at" => "02:30", "keep_full" => 6)
    expect(request).to be_valid
    bad = form(selected: { "docker" => "1", "postgres" => "1", "backup_agent" => "1" }, inputs: { "postgres" => postgres, "backup_agent" => backup.merge("keep_full" => "six") })
    expect(bad.services.dig("backup_agent", "keep_full")).to eq("six")
    expect(bad).not_to be_valid
    expect(bad.errors.full_messages).to include("Backup_agent.keep_full isn't a valid count")
  end

  # POSTGRES-LISTEN: it opens a port, so no form of the settings sets it, and an edit of another one doesn't drop it.
  it "keeps who uses PostgreSQL as main has it, whatever a settings form is sent" do
    expect(form(inputs: { "postgres" => postgres.merge("used_by" => "other_instances") }).services["postgres"].keys).to eq(%w[app_user app_databases app_password])
    main = { "app_user" => "shadetree", "app_databases" => %w[shadetree_staging], "app_password" => { "secret" => "STG_DB_PASSWORD" }, "used_by" => "other_instances" }
    recorded(services: { "docker" => {}, "postgres" => main })
    expect(described_class.edit(instance:, service: "postgres", inputs: { "postgres" => postgres.merge("used_by" => "") }).services["postgres"]).to include("used_by" => "other_instances", "app_databases" => %w[shadetree_staging shadetree_staging_cache])
    expect(form.services["postgres"]).to include("used_by" => "other_instances")
    expect(catalog.fetch("postgres").settings.keys).to eq(%w[app_user app_databases app_password kamal_network kamal_subnet])
    expect { catalog.check_inputs("postgres", main.merge("used_by" => "everyone")) }.to raise_error(ServiceCatalog::Invalid, "postgres.used_by isn't a valid choice")
  end

  it "starts from what main has, and refuses no change, a missing input, a missing dependency and a second open change" do
    recorded(services: { "docker" => {} })
    expect(described_class.new(instance:).services).to eq("docker" => {})
    expect(form(selected: { "docker" => "1" }, inputs: {}).submit!(actor: operator)).to be_nil
    expect(form(selected: { "docker" => "1" }, inputs: {}).tap(&:validate).errors.full_messages).to eq([ "These are the services main has already: nothing to change." ])
    expect(form(inputs: { "postgres" => postgres.except("app_user") }).tap(&:validate).errors.full_messages).to eq([ "Postgres.app_user is required" ])
    expect(form(selected: { "postgres" => "1" }).tap(&:validate).errors.full_messages).to eq([ "Postgres needs docker on the same instance" ])
    change = form.submit!(actor: operator)
    second = form
    expect(second.submit!(actor: operator)).to be_nil
    expect(second.errors.full_messages).to eq([ "Change ##{change.id} for stg-shadetree's services is still open." ])
  end

  it "keeps the rendered bytes when the catalog changes while the change is open (R152-2)" do
    change = form.submit!(actor: operator)
    StoredCatalog.update_all(entries: { "docker" => catalog.data["docker"].to_yaml })
    expect(change.reload.update(pr_number: 7)).to be(true)
    expect(change.paths).to eq([ "tf-config/projects/shadetree/instance_stg-shadetree.services.yml" ])
  end

  # HOSTNAME-FIELD: what a service is opened at, or a tunnel's route, can't be an instance's DNS name; one main has already stays.
  it "refuses a new public hostname that is an instance's DNS name" do
    Instance.create!(tenant: "legacy/shadetree", name: "stats", address: "module.stats", in_git: true, in_state: true, dns_name: "stats.example.net")
    asked = ->(hostname) { form(selected: { "docker" => "1", "plausible" => "1" }, inputs: { "plausible" => { "hostname" => hostname } }) }
    expect(asked.("stats.example.net").tap(&:valid?).errors.full_messages).to eq([ "stats.example.net is stats's DNS name. Choose another hostname" ])
    expect(asked.("numbers.example.net")).to be_valid
    recorded(services: { "docker" => {}, "plausible" => { "hostname" => "stats.example.net" }, "postgres" => { "app_user" => "a", "app_databases" => [ "a" ], "app_password" => { "secret" => "STG_DB_PASSWORD" } } })
    expect(asked.("stats.example.net").tap(&:valid?).errors.full_messages).to eq([])
  end

  it "holds both on the console's own instance: its database stays as it is, and a public hostname isn't an instance's DNS name" do
    allow(MoveRequest).to receive(:console_named?).and_return(true)
    Instance.create!(tenant: "legacy/shadetree", name: "stats", address: "module.stats", in_git: true, in_state: true, dns_name: "stats.example.net")
    kept = postgres.merge("kamal_network" => "kamal", "kamal_subnet" => "172.30.9.0/24")
    recorded(services: form(inputs: { "postgres" => kept }).services.slice("docker", "postgres"))
    asked = ->(network, hostname) { form(selected: { "docker" => "1", "postgres" => "1", "plausible" => "1" }, inputs: { "postgres" => network, "plausible" => { "hostname" => hostname } }).tap(&:valid?).errors.full_messages }
    database = a_string_including("its PostgreSQL stays on the kamal network")
    expect(asked.(postgres, "stats.example.net")).to match([ database ])
    expect(asked.(postgres, "numbers.example.net")).to match([ database ])
    expect(asked.(kept, "stats.example.net")).to eq([ "stats.example.net is stats's DNS name. Choose another hostname" ])
    expect(asked.(kept, "numbers.example.net")).to eq([])
  end

  it "refuses a change of Docker's or PostgreSQL's settings on the console's own instance, and takes one of its backups" do
    allow(MoveRequest).to receive(:console_named?).and_return(true)
    now = { "app_user" => "shadetree", "app_databases" => %w[shadetree_staging], "app_password" => { "secret" => "STG_DB_PASSWORD" }, "kamal_network" => "kamal", "kamal_subnet" => "172.30.9.0/24" }
    recorded(services: { "docker" => {}, "postgres" => now })
    asked = ->(services) { described_class.new(instance:, services:).tap(&:valid?).errors.full_messages }
    by_hand = [ "stg-shadetree runs this console: change its Docker and PostgreSQL by hand." ]
    expect(asked.("docker" => {}, "postgres" => now.merge("app_databases" => %w[shadetree_staging more]))).to eq(by_hand)
    expect(asked.("docker" => {}, "postgres" => now, "backup_agent" => { "method" => "pg_dump", "databases" => %w[shadetree_staging], "interval" => "daily", "at" => "02:00" })).to eq([])
    # Nor removes either, or adds one: approved, that would do nothing.
    expect(asked.("docker" => {})).to eq(by_hand)
    expect(asked.({})).to eq(by_hand)
    InstanceService.last.update!(services: {})
    expect(asked.("docker" => {})).to eq(by_hand)
    expect(asked.("docker" => {}, "postgres" => now)).to eq(by_hand)
    InstanceService.last.update!(services: { "docker" => {}, "postgres" => now })
    allow(MoveRequest).to receive(:console_named?).and_return(false)
    expect(asked.("docker" => {}, "postgres" => now.merge("app_databases" => %w[shadetree_staging more]))).to eq([])
  end

  it "refuses secret names that aren't set, or that the worker's own settings use, and a pending change of the VM (R152-5, R152-7)" do
    expect(form(inputs: { "postgres" => postgres.merge("app_password" => "UNSET_SECRET") }).tap(&:validate).errors.full_messages)
      .to eq([ "UNSET_SECRET isn't set in Settings, Service secrets: set it first" ])
    expect(form(inputs: { "postgres" => postgres.merge("app_password" => "PATH") }).tap(&:validate).errors.full_messages)
      .to eq([ "PATH can't be a service secret's name: Ansible, ssh, git or Python reads it" ])
    expect(form(inputs: { "postgres" => "not a mapping" }).services["postgres"]).to eq({})
    instance.update!(address: "module.stg-shadetree")
    resize = ChangeRequest.create!(root: "legacy/shadetree", title: "Resize", kind: "resize", state: "waiting_for_approval",
                                   files: [ { "write" => { "name" => "stg-shadetree", "num_cpus" => 2, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "Hard disk 1" } } ],
                                   **ChangeRequest.requested_by(operator))
    expect(form.refusal).to eq("Change ##{resize.id} for stg-shadetree is still open: change its services once it is applied or ended.")
    resize.update!(state: "rejected") # a move is a change of the VM's own file too (ACCESS-SEGMENTS): services and backups wait for it
    move = ChangeRequest.new(root: "legacy/fleet", source_root: "legacy/shadetree", title: "Move", kind: "move", state: "failed", merge_sha: "d" * 40, merged_at: Time.current, failure: "no address",
                             target_path: "tf-config/projects/fleet/instance_stg-shadetree.tf", files: [ { "write" => {} } ], **ChangeRequest.requested_by(operator))
    move.save!(validate: false) # TENANT-MOVE: a move out of its root, merged and stopped
    expect(form.refusal).to eq("Change ##{move.id} for stg-shadetree is still open: change its services once it is applied or ended.")
  end

  it "removes every service with an empty selection" do
    recorded(services: { "docker" => {} })
    change = form(selected: {}, inputs: {}).submit!(actor: operator)
    expect(change.title).to eq("Remove stg-shadetree's services in shadetree (Legacy)")
  end

  it "refuses while there is no catalog, the instance isn't created, or its file isn't the console's" do
    recorded(state: "edited")
    expect(form.refusal).to eq("tf-config/projects/shadetree/instance_stg-shadetree.services.yml isn't the console's, or was edited by hand: convert it in a pull request first.")
    expect(form.current).to eq({})
    instance.update!(in_state: false)
    expect(form.refusal).to eq("stg-shadetree isn't in git and created: change its services once main is applied.")
    StoredCatalog.delete_all
    expect(form.refusal).to start_with("Services can be changed once a plan has recorded the catalog")
    expect(form.offered).to eq([])
    StoredCatalog.create!(commit_sha: "a" * 40, entries: { "docker" => "name: other\n" }, synced_at: Time.current)
    expect(form.catalog).to be_nil
  end

  it "refuses a change whose files don't fit the catalog" do
    change = ChangeRequest.new(root: "legacy/shadetree", title: "x", kind: "services", files: [ { "services" => { "name" => "stg-shadetree", "services" => { "nope" => {} } } } ])
    expect(change).not_to be_valid
    expect(change.errors[:files]).to eq([ "don't fit the service catalog: nope isn't in the catalog" ])
    StoredCatalog.delete_all
    expect(change.tap(&:validate).errors[:files]).to eq([ "don't fit the service catalog: no catalog recorded yet: wait for a plan of a tenant's root" ])
    shaped = ChangeRequest.new(root: "legacy/shadetree", title: "x", kind: "services", files: [ { "access" => { "name" => "shadetree", "state" => { "network" => "protected", "host" => "x-vm.hostilecity.net", "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } }, "grants" => [], "egress" => [] } } } ])
    expect(shaped.tap(&:validate).errors[:files]).to include("must be one services file for a services")
  end

  # SERVICES-MARKETPLACE: a request may write the VM's services file after its own, for that VM only.
  it "takes a request's services file only after the VM's file, and only for that VM" do
    write = { "name" => "web", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net",
              "image_ovf" => "/rails/storage/images/debian13-2026-w47.ova", "disk_label" => "disk0" }
    new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true)
    good = ChangeRequest.new(root: "fleet", title: "x", kind: "request", files: [ { "write" => write }, { "services" => { "name" => "web", "services" => { "docker" => {} } } } ])
    expect(good.tap(&:validate).errors[:files]).to eq([])
    expect(good.services_file).to include("name" => "web")
    other = ChangeRequest.new(root: "fleet", title: "x", kind: "request", files: [ { "write" => write }, { "services" => { "name" => "db", "services" => { "docker" => {} } } } ])
    expect(other.tap(&:validate).errors[:files]).to include("must be the instance's file, then its services file, for a request")
    backwards = ChangeRequest.new(root: "fleet", title: "x", kind: "request", files: [ { "services" => { "name" => "web", "services" => {} } }, { "write" => write } ])
    expect(backwards.tap(&:validate).errors[:files]).to include("must be one write for a request")
    expect(ChangeRequest.new(kind: "services", files: [ { "services" => {} } ]).services_file).to be_nil
  end

  # SERVICES-MARKETPLACE: one service at a time, as the marketplace's dialogs change it.
  describe "install, edit and remove" do
    before { recorded(services: { "docker" => {}, "postgres" => { "app_user" => "shadetree", "app_databases" => %w[shadetree_staging], "app_password" => { "secret" => "STG_DB_PASSWORD" } } }) }

    it "orders dependencies before what needs them, recursively" do
      expect(described_class.dependencies(catalog, %w[backup_agent])).to eq(%w[docker postgres])
      expect(described_class.dependencies(catalog, %w[postgres github_runner])).to eq(%w[docker])
      expect(described_class.dependencies(catalog, %w[github_runner])).to eq([]) # RUNNER-DOCKER-OPTIONAL
    end

    it "lists what needs a service, leaving out the roles that are part of it" do
      request = described_class.remove(instance:, service: "docker")
      expect(request.dependents.map(&:name)).to eq(%w[postgres])
      expect(request.tap(&:validate).errors[:base]).to eq([ "Docker can't be removed: PostgreSQL needs it. Remove it first." ])
      expect(described_class.remove(instance:, service: "postgres").dependents).to eq([])
      expect(described_class.new(instance:).dependents).to eq([])
      recorded_two = described_class.remove(instance:, service: "docker")
      allow(recorded_two).to receive(:dependents).and_return([ catalog.fetch("postgres"), catalog.fetch("github_runner") ])
      expect(recorded_two.tap(&:validate).errors[:base]).to eq([ "Docker can't be removed: PostgreSQL and GitHub Actions runner need it. Remove them first." ])
    end

    it "builds the backup role's inputs: pg_dump weekly at 03:00 by default, the app's databases, none for none" do
      expect(described_class.backup_inputs({}, { "app_databases" => %w[app app_cache app_queue] })).to eq("method" => "pg_dump", "databases" => %w[app], "at" => "03:00", "interval" => "weekly")
      expect(described_class.backup_inputs({ method: "pgbackrest", at: "01:00" }, { "app_databases" => %w[app_cache] })).to eq("method" => "pgbackrest", "databases" => %w[app_cache], "at" => "01:00")
      expect(described_class.backup_inputs({ "method" => "none" }, nil)).to be_nil
    end

    # UBI-ROLES (FR-8.7): the fleet agent's words stay its own.
    it "refuses to install or change a service whose role doesn't list the instance's system, and lets it be removed" do
      instance.update!(family: "ubuntu2604")
      problem = ->(request) { request.tap(&:validate).errors.full_messages }
      expect(problem.call(described_class.edit(instance:, service: "postgres", inputs: { "postgres" => postgres.merge("app_databases" => "shop_production") }))).to eq([])
      expect(problem.call(described_class.install(instance:, service: "plausible", inputs: { "plausible" => { "hostname" => "stats.example.net" } }))).to eq([ "Plausible: not available on Ubuntu 26.04 LTS yet." ])
      allow(ImageFamilies).to receive(:[]).with("ubuntu2604").and_return(ImageFamilies.fetch("ubuntu2604").with(fleet_agent_since: nil))
      expect(problem.call(described_class.install(instance:, service: "fleet_agent"))).to eq([ "No agent release supports Ubuntu 26.04 LTS yet." ])
      InstanceService.sole.update!(services: { "docker" => {}, "plausible" => { "hostname" => "stats.example.net" } })
      expect(problem.call(described_class.edit(instance:, service: "plausible", inputs: { "plausible" => { "hostname" => "other.example.net" } }))).to eq([ "Plausible: not available on Ubuntu 26.04 LTS yet." ])
      expect(problem.call(described_class.remove(instance:, service: "plausible"))).to eq([])
    end

    it "has no title or entry for an unknown operation's service" do
      request = described_class.install(instance:, service: "nope")
      expect([ request.entry, request.operation_title, request.added_dependencies ]).to eq([ nil, nil, [] ])
      expect(request.services).to eq(request.current)
    end
  end
end
