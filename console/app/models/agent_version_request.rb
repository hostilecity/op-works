# Settings → Fleet agent (FR-1.5, ADR 0013; mockup fleet-agent.html): a new fleet agent version, checked and turned into
# a change that writes only tf-config/generated/fleet_agent.tfvars (ChangeRequest.propose!). Before the change opens,
# the release must be one a VM can install: fleet-cmdb serves it, and the tag the install reads exists.
class AgentVersionRequest
  include ActiveModel::Model
  include ActiveModel::Attributes

  # What the install fetches (ansible/roles/fleet_agent, FLEET-AGENT-SERVICE): the release's files from fleet-cmdb, and
  # its trust roots from the agent-v<version> tag on GitHub, which the image test boot reads the release key from too.
  REPOSITORY = "hostilecity/fleet-cmdb".freeze
  TAG_FILE = "https://raw.githubusercontent.com/#{REPOSITORY}/refs/tags/agent-v%s/agent/release-keys/current.pub".freeze

  Check = Data.define(:ok, :text)
  # Seconds per connect, handshake and read: the checks run inside a web request, side by side (review R106-4).
  TIMEOUT = 4

  attribute :version, :string

  validate :version_is_new
  validate :nothing_pending

  def version = super.to_s.strip

  # The checks a version passed or failed, once validated.
  def checks = @checks || []

  # The plan run that last read the version on main (Runs::PlanJob), or nil before one has.
  def self.on_main = Run.where(job_type: "plan", state: "succeeded").where.not(agent_version: nil).order(finished_at: :desc, id: :desc).first

  # Creates the change and starts its propose run. Returns the change, or nil when the form has errors or a check failed.
  def submit!(actor:)
    return nil unless valid?

    settings = Integration.for("fleet_cmdb").settings # read here: the threads below make no database queries
    @checks = [ Thread.new { fleet_cmdb_serves(settings) }, Thread.new { tag_exists } ].map(&:value)
    return nil unless @checks.all?(&:ok)

    ChangeRequest.propose!(root: ChangeRequest.agent_version_root, title: "Fleet agent #{version} for new instances",
                           files: [ { "agent_version" => version } ], kind: "agent_version", actor:,
                           audit: { "fleet_agent_version" => [ current_version, version ] })
  rescue ActiveRecord::RecordNotUnique # another proposal won the race for the file's one pending change
    errors.add(:base, "Another fleet agent change was just proposed: see it below.")
    nil
  end

  # The version on main: the last merged change's when it is newer than the last plan's reading, else that reading.
  def current_version
    merged = ChangeRequest.current_agent_version
    seen = self.class.on_main
    return merged&.agent_version unless seen
    return seen.agent_version unless merged

    merged.merged_at > seen.finished_at ? merged.agent_version : seen.agent_version
  end

  private

  def version_is_new
    return errors.add(:version, "must be a bare release such as 0.2.0: three whole numbers with dots, no leading v") unless Generated::AgentVersionFile::VERSION.match?(version)

    errors.add(:version, "is the version on main already") if current_version == version
  end

  # One fleet agent change at a time: what to do about the pending one depends on where it is (review R106-2).
  def nothing_pending
    pending = ChangeRequest.pending.find_by(target_path: Generated::AgentVersionFile::PATH) or return
    next_step = { "waiting_for_approval" => "approve or reject it first", "failed" => "use Plan again on its page first" }.fetch(pending.state, "wait for it to finish")
    errors.add(:base, "Change ##{pending.id} to #{pending.agent_version} is still open: one fleet agent change at a time, so #{next_step}.")
  end

  # The address and pin are fleet-cmdb's integration settings, which aren't secret; no credential is sent.
  def fleet_cmdb_serves(settings)
    return Check.new(false, "fleet-cmdb's address isn't set: Settings, Integrations, fleet-cmdb") if settings["url"].blank?

    response = Integrations::Http.new(pin: settings["certificate_sha256"], timeout: TIMEOUT).get("#{settings['url']}/api/v1/releases/#{version}/manifest")
    return Check.new(true, "fleet-cmdb serves release #{version}") if response.ok?
    return Check.new(false, "fleet-cmdb doesn't serve #{version}: import the release in fleet-cmdb first, or new instances would fail to enroll") if response.status == 404

    Check.new(false, "fleet-cmdb answered HTTP #{response.status} for release #{version}: nothing was opened, try again")
  rescue Integrations::Http::Unreachable => e
    Check.new(false, "Couldn't reach fleet-cmdb (#{e.message}): nothing was opened, try again")
  end

  def tag_exists
    response = Integrations::Http.new(timeout: TIMEOUT).get(format(TAG_FILE, version))
    return Check.new(true, "GitHub has the tag agent-v#{version} that the install reads") if response.ok?
    return Check.new(false, "No tag agent-v#{version} in #{REPOSITORY} on GitHub: publish the release there first") if response.status == 404

    Check.new(false, "GitHub answered HTTP #{response.status} for agent-v#{version}: nothing was opened, try again")
  rescue Integrations::Http::Unreachable => e
    Check.new(false, "Couldn't reach GitHub (#{e.message}): nothing was opened, try again")
  end
end
