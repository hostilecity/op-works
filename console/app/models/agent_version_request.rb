# Settings → Fleet agent (FR-1.5, ADR 0013; mockup fleet-agent.html): a new fleet agent version, checked and turned into
# a change that writes only tf-config/generated/fleet_agent.tfvars (ChangeRequest.propose!). Before the change opens,
# the release must be one a new VM can install: fleet-cmdb serves it, and the tag the enroll script reads exists.
class AgentVersionRequest
  include ActiveModel::Model
  include ActiveModel::Attributes

  # What first boot fetches (modules/cloud-init, fleet-enroll.sh.tftpl): the release's files from fleet-cmdb, and its
  # trust roots and release key from the agent-v<version> tag on GitHub.
  REPOSITORY = "hostilecity/fleet-cmdb".freeze
  TAG_FILE = "https://raw.githubusercontent.com/#{REPOSITORY}/refs/tags/agent-v%s/agent/release-keys/current.pub".freeze

  Check = Data.define(:ok, :text)

  attribute :version, :string

  validate :version_is_new
  validate :nothing_pending

  def version = super.to_s.strip

  # The checks a version passed or failed, once validated.
  def checks = @checks || []

  # Creates the change and starts its propose run. Returns the change, or nil when the form has errors or a check failed.
  def submit!(actor:)
    return nil unless valid?

    @checks = [ fleet_cmdb_serves, tag_exists ]
    return nil unless @checks.all?(&:ok)

    ChangeRequest.propose!(project: ChangeRequest.agent_version_project, title: "Fleet agent #{version} for new VMs",
                           files: [ { "agent_version" => version } ], kind: "agent_version", actor:)
  rescue ActiveRecord::RecordNotUnique # another proposal won the race for the file's one pending change
    errors.add(:base, "Another fleet agent change is waiting: approve or reject it first.")
    nil
  end

  private

  def version_is_new
    return errors.add(:version, "must be a bare release such as 0.2.0: three whole numbers with dots, no leading v") unless Generated::AgentVersionFile::VERSION.match?(version)

    current = ChangeRequest.current_agent_version&.agent_version
    errors.add(:version, "is the version already set") if current == version
  end

  def nothing_pending
    pending = ChangeRequest.pending.find_by(target_path: Generated::AgentVersionFile::PATH) or return
    errors.add(:base, "Change ##{pending.id} to #{pending.agent_version} is waiting: one fleet agent change at a time, so approve or reject it first.")
  end

  # The address and pin are fleet-cmdb's integration settings, which aren't secret; no credential is sent.
  def fleet_cmdb_serves
    settings = Integration.for("fleet_cmdb").settings
    return Check.new(false, "fleet-cmdb's address isn't set: Settings, Integrations, fleet-cmdb") if settings["url"].blank?

    response = Integrations::Http.new(pin: settings["certificate_sha256"]).get("#{settings['url']}/api/v1/releases/#{version}/manifest")
    return Check.new(true, "fleet-cmdb serves release #{version}") if response.ok?
    return Check.new(false, "fleet-cmdb doesn't serve #{version}: import the release in fleet-cmdb first, or new VMs would fail to enroll") if response.status == 404

    Check.new(false, "fleet-cmdb answered HTTP #{response.status} for release #{version}: nothing was opened, try again")
  rescue Integrations::Http::Unreachable => e
    Check.new(false, "Couldn't reach fleet-cmdb (#{e.message}): nothing was opened, try again")
  end

  def tag_exists
    response = Integrations::Http.new.get(format(TAG_FILE, version))
    return Check.new(true, "GitHub has the tag agent-v#{version} that first boot reads") if response.ok?
    return Check.new(false, "No tag agent-v#{version} in #{REPOSITORY} on GitHub: publish the release there first") if response.status == 404

    Check.new(false, "GitHub answered HTTP #{response.status} for agent-v#{version}: nothing was opened, try again")
  rescue Integrations::Http::Unreachable => e
    Check.new(false, "Couldn't reach GitHub (#{e.message}): nothing was opened, try again")
  end
end
