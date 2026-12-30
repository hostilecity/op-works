# A VM's Services tab as a marketplace (SERVICES-MARKETPLACE, FR-4.1, FR-4.2; mockups services-v3-*.html): a card per
# catalog entry that isn't part of another, each in one state, and the tabs of the services that are on main and
# applied. Nothing here changes anything: Install, Edit and Remove are ServicesRequest's, and open a change; Check and
# approve is ServicesMainCheck's (SERVICES-CHECK-APPROVE).
#
# A card's state:
#   installed    on main, and its latest Ansible apply didn't fail on it
#   available    not on main: Install opens a dialog
#   installing   added by the open change of the VM's services file, or on main while a first install runs
#   removing     taken out by the open change
#   failed       on main, but the latest apply stopped at one of its tasks (or, for a VM's first install, at any)
#   not_offered  not on main, and not for this VM: its image family has no fleet agent release (the catalog's family_gate,
#                ADR 0020), the GitHub runner without a passing GitHub App integration, or a role Ansible doesn't install
#
# The fleet agent (FLEET-AGENT-SERVICE) is a card like the others, without a tab: installed, it says whether Fleet Security
# has the host online and links to it; Remove is on the card.
#
# Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE, ADR 0025) is a card too, though no Ansible role: generated Terraform in
# the instance's tenant root, installed when its access-control file is on main (AccessControl), with an Access Control
# tab. It is offered only in a new tenant's root.
class ServiceMarketplace
  Card = Data.define(:entry, :state, :change, :run, :task, :message) do
    def initialize(change: nil, run: nil, task: nil, message: nil, **rest) = super
    def installed_group? = %i[installed removing failed].include?(state)

    # The words search matches: name, title, description and category.
    def text = [ entry.name, entry.title, entry.description, entry.category_label ].compact.join(" ").downcase
  end

  # The latest Ansible apply of the VM's services that failed: its run, the task it stopped at, that task's role (nil
  # when the task belongs to no role, such as reaching the VM), and why the run says it failed.
  Failure = Data.define(:run, :task, :role, :message)

  SHOWS = %w[installed available].freeze
  RUNNER_NEEDS = "Set up the GitHub integration first".freeze
  # A failed task's line, and the task line before it, in Ansible's default output.
  FAILED_LINE = '^(fatal|failed): \\['.freeze
  TASK = /\ATASK \[(?:(?<role>[a-z_][a-z0-9_]*) : )?(?<task>[^\]]+)\]/

  attr_reader :instance, :request

  def initialize(instance, request: ServicesRequest.new(instance:))
    @instance = instance
    @request = request
  end

  def catalog = request.catalog

  def current = request.current

  def cards
    @cards ||= (catalog ? catalog.cards + [ AccessControl::ENTRY ] : []).map { card_for(_1) }
                                             .sort_by { [ ServiceCatalog::CATEGORIES.keys.index(_1.entry.category) || 99, _1.entry.title ] }
  end

  def card(name) = cards.find { _1.entry.name == name }

  # The instance's Cloudflare Access, read once.
  def access = @access ||= AccessControl.new(instance)

  # The entry a tab is for: a catalog role's, or Cloudflare Access's.
  def entry(name) = name == AccessControl::SERVICE ? AccessControl::ENTRY : catalog.fetch(name)

  # The services with a tab of their own: on main and installed by Ansible (the fleet agent has none), applied or whose
  # install failed, so its settings can be edited and it can be removed there.
  def tab_entries = cards.select { %i[installed failed].include?(_1.state) && _1.entry.tab? }.map(&:entry)

  # The cards that match a search (name, description or category), a show (installed or available) and a category.
  def filtered(q: nil, show: nil, category: nil)
    words = q.to_s.strip.downcase
    cards.select do |card|
      (words.empty? || card.text.include?(words)) && (show.nil? || card.installed_group? == (show == "installed")) && (category.nil? || card.entry.category == category)
    end
  end

  # { category => count } for the chips: only categories that have a service, in the catalog's order.
  def categories(cards)
    counts = cards.filter_map { _1.entry.category }.tally
    ServiceCatalog::CATEGORIES.keys.select { counts.key?(_1) }.index_with { counts[_1] }
  end

  # The VM's latest Ansible apply when it failed: a services change's apply, or the first install after a request.
  def failure
    return @failure if defined?(@failure)

    run = latest_apply
    @failure = run&.state == "failed" ? Failure.new(run:, **failed_task(run)) : nil
  end

  # The change whose install is the VM's first: the request that created it, when it wrote its services file, or its
  # latest rebuild since, applied with services to install again (VOLUME-REBUILD; review of #359), whose Retry runs
  # that install again.
  def request_change
    return @request_change if defined?(@request_change)

    found = changes_of { |name| Generated::Writer.path_for(instance.tenant, name) }.where(kind: %w[request rebuild], root: instance.tenant, state: "applied").order(:id).last
    @request_change = found && (found.kind == "rebuild" ? found.services_plan_hash : found.services_file) ? found : nil
  end

  # Whether Retry may run the first install again: it is what failed last, Ansible didn't refuse it for a changed file or
  # roles, and no services change has been applied since (from then on, main's file is that change's, not the request's).
  def retry_install?
    run = failure&.run
    return false unless run&.job_type == "service_install" && run.failure_reason != "needs_approval" && request_change&.services_plan_hash
    return false unless request_change.instance_name == instance.name # renamed since: that install knows it by its old name

    !services_changes.where(state: "applied").where("id > ?", request_change.id).exists?
  end

  # Whether Check and approve is offered (SERVICES-CHECK-APPROVE): a check of main's services file and Ansible roles as
  # they are now, which once approved applies them, for when nothing else goes on. The VM's first install failed and Retry
  # can't run it (refused for a changed fingerprint, or a services change applied since), Check and approve's own apply
  # failed, or, with no failed apply, the latest check found drift. Never while ServicesRequest refuses a change (one of
  # the file or the VM is open, say), nor with no services on main.
  def check_and_approve?
    return false if current.empty? || request.refusal || retry_install?

    run = failure&.run
    return ServiceCheck.latest_for(instance)&.state == "drifted" unless run

    run.job_type == "service_install" || ChangeRequest.find_by(id: run.parameters["change_request"])&.checks_main? || false
  end

  # Check and approve's change while it is open, which the failed card links to.
  def check_change = request.pending_change&.then { _1.checks_main? ? _1 : nil }

  # The first install after the VM's request, while it is queued or running.
  def installing_run
    run = latest_apply
    run if run&.job_type == "service_install" && %w[queued running].include?(run.state)
  end

  private

  # The instance's changes of one of its files, those from before a rename included (INSTANCE-RENAME).
  def changes_of(&) = ChangeRequest.through_renames(instance, &)

  def services_changes = changes_of { |name| Generated::ServicesFile.path_for(instance.tenant, name) }.where(kind: "services")

  # Cloudflare Access's: not offered, with no message, while the token or the account can't be used for it, which its row
  # says with where to put it right (ServicesHelper#access_integration_words).
  def access_card
    state = access.card_state
    state = :not_offered if state == :available && AccessControlRequest.new(instance:, operation: "install").token_refusal
    Card.new(entry: AccessControl::ENTRY, state:, change: access.pending_change, message: access.refusal)
  end

  def card_for(entry)
    return access_card if entry.terraform?
    return Card.new(entry:, state: :not_offered) unless entry.ansible?

    name = entry.name
    change = request.pending_change
    pending = change&.files&.first&.dig("services", "services")
    on_main = current.key?(name)
    if pending.is_a?(Hash) && pending.key?(name) != on_main
      return Card.new(entry:, state: on_main ? :removing : :installing, change:)
    end
    # The GitHub runner (RUNNER-REGISTRATION-SCOPE) registers to what the GitHub App integration's last test found.
    return Card.new(entry:, state: :not_offered, message: RUNNER_NEEDS) if !on_main && entry.runner? && !Integrations::GithubApp.ready?
    return Card.new(entry:, state: :available) if !on_main && entry.family_refusal(instance.family).nil?
    return Card.new(entry:, state: :not_offered, message: entry.family_refusal(instance.family)) unless on_main
    return Card.new(entry:, state: :installing, run: installing_run) if installing_run

    failed = failure && (failure.role ? [ name, *catalog.parts_of(name).map(&:name) ].include?(failure.role) : failure.run.job_type == "service_install")
    failed ? Card.new(entry:, state: :failed, run: failure.run, task: failure.task, message: failure.message) : Card.new(entry:, state: :installed)
  end

  def latest_apply
    return @latest_apply if defined?(@latest_apply)

    tenant = instance.tenant
    changes = services_changes.pluck(:id).map(&:to_s)
    # Only the first install of this VM's own request: an earlier VM of the same name had its own.
    installs = Run.where(root: tenant, job_type: "service_install").where("parameters->>'change_request' = ?", request_change&.id.to_s)
    applies = Run.where(root: tenant, job_type: "service_apply").where("parameters->>'change_request' IN (?)", changes.presence || [ "" ])
    @latest_apply = installs.or(applies).order(id: :desc).first
  end

  def failed_task(run)
    lines = run.log_lines.where(stream: "out")
    failed = lines.where("text ~ ?", FAILED_LINE).reorder(:position).first
    task = failed && lines.where("text LIKE 'TASK [%'").where(position: ...failed.position).reorder(position: :desc).first
    match = task && TASK.match(task.text.strip)
    said = run.failure_said
    { task: match && match[:task].strip, role: match && match[:role], message: said.presence || run.summary.presence }
  end
end
