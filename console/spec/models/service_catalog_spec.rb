require "rails_helper"

# The service catalog (P4-ROLES, FR-4.1, ADR 0009): ansible/roles/*/meta/console.yml, with closed input types.
RSpec.describe ServiceCatalog do
  let(:repo) { Rails.root.join("..") }
  let(:catalog) { described_class.new(repo) }
  let(:root) { Pathname(Dir.mktmpdir) }

  after { FileUtils.rm_rf(root) }

  def role(name, entry)
    root.join(described_class::ROLES, name, "meta").tap(&:mkpath).join("console.yml").write(entry.is_a?(String) ? entry : entry.to_yaml)
  end

  def entry(name, **more)
    { "name" => name, "title" => name.capitalize, "version" => 1, "description" => "d", "installed_by" => "ansible", "depends_on" => [],
      "inputs" => {}, "ports" => [], "check" => "c", "uninstall" => "u" }.merge(more.stringify_keys)
  end

  it "reads the repository's entries, all from Ansible, the fleet agent too (FLEET-AGENT-SERVICE)" do
    expect(catalog.entries.keys).to eq(%w[backup_agent cloudflare_tunnel docker fleet_agent github_runner plausible postgres])
    expect(catalog.fetch("postgres")).to have_attributes(title: "PostgreSQL", depends_on: [ "docker" ], ansible?: true)
    expect(catalog.fetch("postgres").inputs.transform_values { _1["type"] }).to eq("app_user" => "identifier", "app_databases" => "identifiers",
                                                                                 "app_password" => "secret", "kamal_network" => "identifier", "kamal_subnet" => "subnet24",
                                                                                 "data_volume" => "volume", "used_by" => "choice")
    expect(catalog.fetch("fleet_agent")).to have_attributes(installed_by: "ansible", ansible?: true, inputs: { "version" => include("type" => "release", "required" => false) }, removes: "uninstall", uninstalls?: true, family_gate: "fleet_agent", agent?: true, tab?: false)
    expect(catalog.fetch("postgres")).to have_attributes(removes: "stop_managing", uninstalls?: false, family_gate: nil, agent?: false, tab?: true)
    expect { catalog.fetch("nginx") }.to raise_error(described_class::Invalid, "nginx isn't in the catalog")
  end

  # Request instance's cards (REQUEST-STEPS). The releases before it refuse the field, so an entry may be without it.
  it "has an entry's one-line summary, and its description without one" do
    entry = { "name" => "x", "title" => "X", "version" => 1, "description" => "A long one.", "installed_by" => "ansible", "check" => "c", "uninstall" => "u" }
    expect(described_class.from_data("x" => entry).fetch("x").short).to eq("A long one.")
    expect(described_class.from_data("x" => entry.merge("summary" => "Short.")).fetch("x").short).to eq("Short.")
  end

  it "checks inputs against their types, closed: no unknown input, no shell, no value for a secret" do
    good = { "app_user" => "shadetree", "app_databases" => %w[a b], "app_password" => { "secret" => "SHADETREE_DB_PASSWORD" } }
    expect(catalog.check_inputs("postgres", good)).to eq(good)
    expect(catalog.check_inputs("postgres", good.merge("kamal_network" => "kamal", "kamal_subnet" => "172.30.5.0/24"))).to be_present
    expect(catalog.check_inputs("docker", {})).to eq({})
    # The fleet agent's release, chosen at install (owner, 2026-12-17): X.Y.Z, or none in a file from before the input.
    expect(catalog.check_inputs("fleet_agent", { "version" => "0.2.0" })).to eq("version" => "0.2.0")
    expect(catalog.check_inputs("fleet_agent", {})).to eq({})
    [ "v0.2.0", "0.2", "1.3.0-rc.1", 2 ].each do |version|
      expect { catalog.check_inputs("fleet_agent", { "version" => version }) }.to raise_error(described_class::Invalid, "fleet_agent.version isn't a valid release"), version.inspect
    end
    # RUNNER-REGISTRATION-SCOPE: one target, a count up to the entry's max, the shared labels and an optional user; no token.
    runner = { "target" => "org:example-org", "runners" => 3, "labels" => %w[deploy], "user" => "runner" }
    expect(catalog.check_inputs("github_runner", runner)).to eq(runner)
    expect(catalog.check_inputs("github_runner", runner.merge("target" => "repo:jane-doe/side-project").except("user"))).to be_present
    expect { catalog.check_inputs("github_runner", runner.merge("labels" => [ "Op_Works" ])) }.to raise_error(described_class::Invalid, /labels isn't a valid labels/)
    expect { catalog.check_inputs("github_runner", runner.merge("labels" => %w[a a])) }.to raise_error(described_class::Invalid, /labels isn't a valid labels/)
    [ "example-org", "org:example-org/web-app", "repo:example-org", "user:jane-doe", 7 ].each do |target|
      expect { catalog.check_inputs("github_runner", runner.merge("target" => target)) }.to raise_error(described_class::Invalid, /target isn't a valid runner_target/), target.inspect
    end
    [ 0, 21, "2" ].each { expect { catalog.check_inputs("github_runner", runner.merge("runners" => _1)) }.to raise_error(described_class::Invalid, /runners isn't a valid count/) }
    [ "root", "postgres", "cloudflared", "Runner", 1 ].each do |user|
      expect { catalog.check_inputs("github_runner", runner.merge("user" => user)) }.to raise_error(described_class::Invalid, /user isn't a valid unix_user/), user.inspect
    end
    expect { catalog.check_inputs("github_runner", runner.merge("registration_token" => { "secret" => "RUNNER_TOKEN" })) }.to raise_error(described_class::Invalid, "github_runner has no input registration_token")
    expect(catalog.fetch("github_runner")).to have_attributes(runner?: true, fixed_inputs: [ "user" ], removes: "uninstall", uninstalls?: true)
    expect(catalog.fetch("docker")).to have_attributes(runner?: false, fixed_inputs: [ "data_root_volume" ], settings: {})
    # VOLUME-ROLES: a placeable path is a volume's name; the instance's own volumes are the form's and the inventory's to check.
    expect(catalog.check_inputs("docker", "data_root_volume" => "data")).to eq("data_root_volume" => "data")
    expect { catalog.check_inputs("docker", "data_root_volume" => "/srv/data") }.to raise_error(described_class::Invalid, "docker.data_root_volume isn't a valid volume")
    expect(catalog.fetch("postgres").placements.keys).to eq([ "data_volume" ])
    {
      good.merge("shell" => "rm -rf /") => "postgres has no input shell",
      good.except("app_user") => "postgres.app_user is required",
      good.merge("kamal_network" => "kamal") => "postgres.kamal_network and postgres.kamal_subnet are set together",
      good.merge("app_user" => "a'; DROP ROLE x; --") => "postgres.app_user isn't a valid identifier",
      good.merge("app_user" => 7) => "postgres.app_user isn't a valid identifier",
      good.merge("app_databases" => []) => "postgres.app_databases isn't a valid identifiers",
      good.merge("app_databases" => %w[a a]) => "postgres.app_databases isn't a valid identifiers",
      good.merge("app_password" => "hunter2") => "postgres.app_password isn't a valid secret",
      good.merge("app_password" => { "secret" => "lower" }) => "postgres.app_password isn't a valid secret",
      good.merge("kamal_network" => "kamal", "kamal_subnet" => "8.8.8.0/24") => "postgres.kamal_subnet isn't a valid subnet24",
      good.merge("kamal_network" => "kamal", "kamal_subnet" => "172.30.5.0/16") => "postgres.kamal_subnet isn't a valid subnet24",
      good.merge("kamal_network" => "kamal", "kamal_subnet" => "172.30.5.1/24") => "postgres.kamal_subnet isn't a valid subnet24",
      good.merge("kamal_network" => "kamal", "kamal_subnet" => "nope") => "postgres.kamal_subnet isn't a valid subnet24",
      good.merge("kamal_network" => "kamal", "kamal_subnet" => 24) => "postgres.kamal_subnet isn't a valid subnet24",
      good.merge("kamal_network" => "kamal", "kamal_subnet" => "fd00::/24") => "postgres.kamal_subnet isn't a valid subnet24",
      # Only RFC 1918, as ansible/inventory.py checks it (R116-8).
      good.merge("kamal_network" => "kamal", "kamal_subnet" => "127.0.0.0/24") => "postgres.kamal_subnet isn't a valid subnet24",
      good.merge("kamal_network" => "kamal", "kamal_subnet" => "169.254.1.0/24") => "postgres.kamal_subnet isn't a valid subnet24",
      good.merge("kamal_network" => "kamal", "kamal_subnet" => "192.0.2.0/24") => "postgres.kamal_subnet isn't a valid subnet24"
    }.each { |inputs, message| expect { catalog.check_inputs("postgres", inputs) }.to raise_error(described_class::Invalid, message) }
    expect { catalog.check_inputs("postgres", "x") }.to raise_error(described_class::Invalid, "postgres's inputs must be a mapping")
    expect(catalog.check_inputs("fleet_agent", {})).to eq({})
    expect { catalog.check_inputs("fleet_agent", { "token" => "x" }) }.to raise_error(described_class::Invalid, "fleet_agent has no input token") # its token is never in a file
  end

  it "checks a repository input, which no role of the repository has now" do
    role("x", entry("x", "inputs" => { "repo" => { "label" => "Repository", "type" => "repository", "required" => true } }))
    found = described_class.new(root)
    expect(found.check_inputs("x", { "repo" => "example-org/web-app" })).to eq("repo" => "example-org/web-app")
    expect { found.check_inputs("x", { "repo" => "web-app" }) }.to raise_error(described_class::Invalid, "x.repo isn't a valid repository")
  end

  it "checks the backup agent's choice, time and count inputs (P5-AGENT)" do
    good = { "method" => "pgbackrest", "databases" => %w[shadetree], "interval" => "weekly", "at" => "02:30", "keep_full" => 4 }
    expect(catalog.check_inputs("backup_agent", good)).to eq(good)
    {
      good.merge("method" => "restic") => "backup_agent.method isn't a valid choice",
      good.merge("method" => 1) => "backup_agent.method isn't a valid choice",
      good.merge("at" => "24:00") => "backup_agent.at isn't a valid time",
      good.merge("at" => "2:30") => "backup_agent.at isn't a valid time",
      good.merge("keep_full" => 0) => "backup_agent.keep_full isn't a valid count",
      good.merge("keep_full" => "4") => "backup_agent.keep_full isn't a valid count",
      good.merge("keep_full" => 3651) => "backup_agent.keep_full isn't a valid count"
    }.each { |inputs, message| expect { catalog.check_inputs("backup_agent", inputs) }.to raise_error(described_class::Invalid, message) }
  end

  # PLAUSIBLE-SERVICE: the hostname it is opened at, one lowercase name and nothing that could reach its URL or compose file.
  it "checks a hostname input" do
    expect(catalog.fetch("plausible")).to have_attributes(depends_on: [ "docker" ], removes: "stop_managing", tab?: true, settings: { "hostname" => include("type" => "hostname", "required" => true) })
    expect(catalog.check_inputs("plausible", "hostname" => "stats.example.com")).to eq("hostname" => "stats.example.com")
    expect { catalog.check_inputs("plausible", {}) }.to raise_error(described_class::Invalid, "plausible.hostname is required")
    [ "https://stats.example.com", "stats.example.com/x", "stats.example.com:8000", "Stats.example.com", "stats", "*.example.com", "stats.example.com\nX: y", "stats.example.com\n", 7 ].each do |bad|
      expect { catalog.check_inputs("plausible", "hostname" => bad) }.to raise_error(described_class::Invalid, "plausible.hostname isn't a valid hostname"), bad.inspect
    end
  end

  # SERVICE-REACH: each role's own files name what it reaches, so a host added there is added to its list too.
  it "lists every host that a role's files name, with a port and an alias" do
    named = ->(role) { repo.join("ansible/roles", role).glob("{tasks,templates,defaults,vars}/**/*").select(&:file?).flat_map { |file| file.readlines.grep_v(/\A\s*#/).join.scan(%r{\bhttps://([a-z0-9.-]+\.[a-z]{2,})(?=[/"'\s])}).flatten } }
    elsewhere = { "backup_agent" => %w[www.googleapis.com], "fleet_agent" => %w[fleet-vm.hostilecity.net] } # the name of a permission, never asked; and Fleet Security itself
    catalog.entries.each do |role, entry|
      listed = entry.reach.flat_map { _1.hosts.values.flatten }
      expect(named.(role).uniq - listed - elsewhere.fetch(role, [])).to be_empty, "#{role}: #{named.(role).uniq - listed}"
      expect(entry.reach).to all(satisfy { |to| to.instance || (to.hosts.keys.sort == entry.platforms.sort && to.aliases.keys.sort == entry.platforms.sort) })
    end
    expect(catalog.entries.reject { |_, entry| entry.reach.any? }).to be_empty
    images = catalog.entries.keys.select { |role| repo.join("ansible/roles", role).glob("templates/*").any? { |file| file.read.match?(/^\s+image: /) } }
    expect(images - %w[backup_agent]).to all(satisfy { |role| catalog.fetch(role).reach.map { _1.to_for("debian13") }.include?("Docker Hub's downloads") }) # pgBackRest's is built from PostgreSQL's
  end

  # An entry recorded before SERVICE-REACH, until the next plan of main.
  it "reads an entry that still has egress in words" do
    data = entry("x", "egress" => [ "anywhere" ])
    expect(described_class.from_data("x" => data).fetch("x").reach).to eq([])
  end

  it "refuses a malformed entry" do
    input = { "label" => "L", "type" => "identifier" }
    there = { "to" => "A", "why" => "b", "hosts" => [ "a.example.com" ], "port" => 443, "aliases" => [ "A" ] }
    placed = { "label" => "Data", "type" => "volume", "fixed" => true, "default_path" => "/var/lib/x", "folder" => "x" }
    {
      "not a mapping" => "x: its catalog entry must be a mapping",
      entry("x", "summary" => "a\nb") => "x: summary must be one line of 1 to 80 characters",
      entry("x", "extra" => 1) => "x: unknown fields extra",
      entry("y") => "x: name must be x",
      entry("x", "installed_by" => "hand") => "x: installed_by must be one of ansible, cloud-init",
      entry("x", "version" => "1") => "x: version must be a whole number",
      entry("x", "check" => " ") => "x: check is required",
      entry("x", "inputs" => []) => "x: inputs must be a mapping",
      entry("x", "inputs" => { "Bad" => input }) => "x.Bad: input names are lowercase identifiers",
      entry("x", "inputs" => { "a" => "b" }) => "x.a: must be a mapping",
      entry("x", "inputs" => { "a" => input.merge("shell" => true) }) => "x.a: unknown fields shell",
      entry("x", "inputs" => { "a" => input.merge("type" => "string") }) => "x.a: type must be one of identifier, identifiers, labels, label, repository, subnet24, secret, choice, time, count, routes, release, runner_target, unix_user, volume, hostname, time_zone",
      entry("x", "inputs" => { "a" => input.merge("max" => 3) }) => "x.a: max is for a count, a whole number from 1 to 3650",
      entry("x", "inputs" => { "a" => input.merge("type" => "count", "max" => 4000) }) => "x.a: max is for a count, a whole number from 1 to 3650",
      entry("x", "inputs" => { "a" => input.merge("reserved" => [ "root" ]) }) => "x.a: reserved is for a unix_user, a list of user names",
      entry("x", "inputs" => { "a" => input.merge("type" => "unix_user", "reserved" => [ "Root" ]) }) => "x.a: reserved is for a unix_user, a list of user names",
      entry("x", "inputs" => { "a" => input.merge("fixed" => "yes") }) => "x.a: fixed is true or false",
      entry("x", "inputs" => { "a" => input.merge("type" => "unix_user", "default" => "root") }) => "x.a: its default isn't a valid unix_user",
      entry("x", "inputs" => { "a" => input.merge("label" => "") }) => "x.a: label is required",
      entry("x", "inputs" => { "a" => input.merge("type" => "choice") }) => "x.a: a choice lists its choices",
      entry("x", "inputs" => { "a" => input.merge("type" => "choice", "choices" => [ "Bad Choice" ]) }) => "x.a: a choice lists its choices",
      entry("x", "inputs" => { "a" => input.merge("choices" => [ "a" ]) }) => "x.a: only a choice has choices",
      entry("x", "inputs" => { "a" => input.merge("together_with" => "b"), "b" => input }) => "x.a: together_with must name an input that names it back",
      entry("x", "depends_on" => [ "docker" ]) => "x depends on docker, not in the catalog",
      entry("x", "category" => "games") => "x: category must be one of runtime, databases, security, ci, networking, monitoring, storage, mail, agents",
      entry("x", "icon" => "logo") => "x: icon must be one of container, database, runner, agent, network, monitor, storage, mail, box, tunnel, shield",
      entry("x", "part_of" => "x") => "x: part_of must name another role",
      entry("x", "part_of" => "y") => "x is part of y, not in the catalog",
      entry("x", "removes" => "delete") => "x: removes must be one of stop_managing, uninstall",
      entry("x", "platforms" => []) => "x: platforms must list image families: debian13, ubuntu2604",
      entry("x", "platforms" => %w[debian13 arch]) => "x: platforms must list image families: debian13, ubuntu2604",
      entry("x", "platforms" => %w[debian13 debian13]) => "x: platforms must list image families: debian13, ubuntu2604",
      entry("x", "platforms" => "debian13") => "x: platforms must list image families: debian13, ubuntu2604",
      entry("x", "family_gate" => "ubuntu") => "x: family_gate must be one of fleet_agent",
      entry("x", "reach" => "anywhere") => "x: reach must list destinations",
      entry("x", "reach_note" => "a\nb") => "x: reach_note must be one line of 1 to 160 characters",
      entry("x", "reach" => [ "anywhere" ]) => "x: its destination 1 must be a mapping",
      entry("x", "reach" => [ there, there.deep_dup.merge("url" => "x") ]) => "x: its destination 2 has unknown fields url",
      entry("x", "reach" => [ there.merge("port" => 0) ]) => "x: its destination 1 needs a port",
      entry("x", "reach" => [ there.merge("protocol" => "any") ]) => "x: its destination 1 needs a protocol: TCP, UDP, TCP/UDP",
      entry("x", "reach" => [ there.merge("hosts" => [ "https://a.example.com" ]) ]) => "x: its destination 1 needs hosts, for each system it installs on",
      entry("x", "reach" => [ there.except("aliases") ]) => "x: its destination 1 needs aliases, for each system it installs on",
      entry("x", "platforms" => %w[debian13 ubuntu2604], "reach" => [ there.merge("to" => { "debian13" => "A" }) ]) => "x: its destination 1 needs to, for each system it installs on",
      entry("x", "reach" => [ there.merge("when" => { "a" => "b" }) ]) => "x: its destination 1 is when a choice of its own is made",
      entry("x", "reach" => [ there.merge("instance" => "fleet_cmdb") ]) => "x: its destination 1 is to fleet_cmdb, or to hosts by aliases",
      entry("x", "reach" => [ there.except("hosts", "aliases").merge("instance" => "web-1") ]) => "x: its destination 1 is to fleet_cmdb, or to hosts by aliases",
      entry("x", "installed_by" => "cloud-init", "inputs" => { "a" => input }) => "x: a role cloud-init installs takes no inputs",
      # VOLUME-ROLES: a placeable path is fixed, never required, with its path on the system disk and its folder.
      entry("x", "inputs" => { "a" => input.merge("folder" => "x") }) => "x.a: default_path and folder are for a volume",
      entry("x", "inputs" => { "a" => placed.merge("fixed" => false) }) => "x.a: a volume is fixed, set at install",
      entry("x", "inputs" => { "a" => placed.merge("required" => true) }) => "x.a: a volume isn't required: its path stays on the system disk without one",
      entry("x", "inputs" => { "a" => placed.merge("default" => "data") }) => "x.a: a volume has no default",
      entry("x", "inputs" => { "a" => placed.merge("default_path" => "var/lib/x") }) => "x.a: default_path must be an absolute path",
      entry("x", "inputs" => { "a" => placed.merge("folder" => "../x") }) => "x.a: folder must be a relative path of lowercase names",
      entry("x", "inputs" => { "a" => placed, "b" => placed.dup }) => "x.a and x.b share the folder x",
      entry("x", "inputs" => { "a" => placed.merge("default_path" => "/opt/../etc") }) => "x.a: default_path must be an absolute path",
      entry("x", "inputs" => { "a" => placed, "b" => placed.merge("folder" => "x/y") }) => "x.b's folder x/y is inside x.a's, x"
    }.each do |data, message|
      FileUtils.rm_rf(root.join(described_class::ROLES))
      role("x", data)
      expect { described_class.new(root) }.to raise_error(described_class::Invalid, message)
    end
  end

  # SERVICES-MARKETPLACE (ADR 0009 amendment): each role's category and icon, and backups as part of PostgreSQL.
  it "gives every role a category and an icon, and makes the backup agent part of PostgreSQL, with no card of its own" do
    expect(catalog.entries.values.map { [ _1.name, _1.category, _1.icon, _1.part_of ] }).to eq([
      %w[backup_agent databases database postgres], [ "cloudflare_tunnel", "networking", "tunnel", nil ], [ "docker", "runtime", "container", nil ], [ "fleet_agent", "agents", "agent", nil ],
      [ "github_runner", "ci", "runner", nil ], [ "plausible", "monitoring", "monitor", nil ], [ "postgres", "databases", "database", nil ]
    ])
    expect(catalog.cards.map(&:name)).to eq(%w[cloudflare_tunnel docker fleet_agent github_runner plausible postgres])
    expect(catalog.parts_of("postgres").map(&:name)).to eq(%w[backup_agent])
    expect(catalog.fetch("github_runner").category_label).to eq("CI/CD")
  end

  # FLEET-AGENT-SERVICE (ADR 0020): the agent isn't offered on a family no agent release supports; an unknown family is.
  it "gates a role on the image family" do
    agent = catalog.fetch("fleet_agent")
    expect(agent.family_refusal("debian13")).to be_nil
    expect(agent.family_refusal("ubuntu2604")).to be_nil
    allow(ImageFamilies).to receive(:[]).and_call_original
    allow(ImageFamilies).to receive(:[]).with("ubuntu2604").and_return(ImageFamilies["ubuntu2604"].with(fleet_agent_since: nil))
    expect(agent.family_refusal("ubuntu2604")).to eq("No agent release supports Ubuntu 26.04 LTS yet")
    expect(agent.family_refusal("gone")).to eq("Not available on gone yet")
    expect(agent.family_refusal(nil)).to be_nil
    expect(catalog.fetch("docker").family_refusal("ubuntu2604")).to be_nil
  end

  # UBI-ROLES (FR-8.7): a role lists the image families it was run on, Debian 13 alone when it lists none.
  it "installs a role only on the families it lists" do
    expect(catalog.entries.values.select { _1.platforms.include?("ubuntu2604") }.map(&:name)).to eq(%w[backup_agent docker fleet_agent postgres])
    expect(catalog.entries.values.map(&:platforms)).to all(include("debian13"))
    plausible = catalog.fetch("plausible")
    expect([ nil, "debian13" ].map { plausible.family_refusal(_1) }).to eq([ nil, nil ])
    expect(plausible.family_refusal("ubuntu2604")).to eq("Not available on Ubuntu 26.04 LTS yet")
    role("a", entry("a", "platforms" => %w[ubuntu2604]))
    expect(described_class.new(root).fetch("a").family_refusal("debian13")).to eq("Not available on Debian 13 yet")
    role("b", entry("b", "platforms" => %w[debian13 ubuntu2604], "depends_on" => [ "a" ]))
    expect { described_class.new(root) }.to raise_error(described_class::Invalid, "b lists debian13, which a, which it needs, doesn't")
  end

  it "refuses a part that isn't a dependency, or a part of a part, and defaults the icon" do
    role("a", entry("a"))
    role("b", entry("b", "part_of" => "a"))
    expect { described_class.new(root) }.to raise_error(described_class::Invalid, "b is part of a, so it depends on it")
    role("b", entry("b", "part_of" => "a", "depends_on" => [ "a" ]))
    role("c", entry("c", "part_of" => "b", "depends_on" => [ "b" ]))
    expect { described_class.new(root) }.to raise_error(described_class::Invalid, "c is part of b, which is itself part of another")
    FileUtils.rm_rf(root.join(described_class::ROLES, "c"))
    expect(described_class.new(root).fetch("a")).to have_attributes(icon: "box", category: nil, category_label: nil, card?: true)
  end
end
