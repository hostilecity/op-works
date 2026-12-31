module ApplicationHelper
  # The favicons' and logo's version in their URLs (shared/_icon_links): public/ is cached for a year without digests.
  ICON_VERSION = 2
  # Main navigation (FR-S.6); Tenants comes right after Overview (owner, 2026-12-30). Each entry: label, path helper,
  # icon. No Backups or Services area: backups are on a VM's PostgreSQL tab, and services are managed on each instance's
  # page (owner, 2026-12-17).
  NAV = [
    [ "Overview", :root_path, :overview ],
    [ "Tenants", :tenants_path, :tenants ],
    [ "Instances", :instances_path, :instances ],
    [ "Disks", :disks_path, :disks ],
    [ "Images", :images_path, :images ],
    [ "Activity", :activity_path, :activity ],
    [ "Settings", :integrations_path, :settings ]
  ].freeze

  # Stroke icons drawn inline, so the page needs no icon font or extra request.
  ICONS = {
    overview: '<rect x="3" y="3" width="7" height="7" rx="1"/><rect x="14" y="3" width="7" height="7" rx="1"/><rect x="3" y="14" width="7" height="7" rx="1"/><rect x="14" y="14" width="7" height="7" rx="1"/>',
    instances: '<rect x="3" y="4" width="18" height="7" rx="1.5"/><rect x="3" y="13" width="18" height="7" rx="1.5"/><path d="M7 7.5h.01M7 16.5h.01"/>',
    tenants: '<rect x="3" y="3" width="18" height="6" rx="1.5"/><rect x="3" y="15" width="7" height="6" rx="1.5"/><rect x="14" y="15" width="7" height="6" rx="1.5"/><path d="M12 9v3M6.5 15v-3h11v3"/>',
    disks: '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 14h18"/><path d="M17 17h.01"/>',
    images: '<path d="M12 3l9 5-9 5-9-5 9-5z"/><path d="M3 13l9 5 9-5"/>',
    services: '<path d="M21 8l-9-5-9 5v8l9 5 9-5V8z"/><path d="M3 8l9 5 9-5M12 13v8"/>',
    activity: '<path d="M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01"/>',
    settings: '<circle cx="12" cy="12" r="3"/><path d="M12 2v3M12 19v3M4.9 4.9l2.1 2.1M17 17l2.1 2.1M2 12h3M19 12h3M4.9 19.1L7 17M17 7l2.1-2.1"/>',
    search: '<circle cx="11" cy="11" r="7"/><path d="M20 20l-3.5-3.5"/>',
    bell: '<path d="M6 8a6 6 0 1 1 12 0c0 7 3 9 3 9H3s3-2 3-9"/><path d="M10 21h4"/>',
    plus: '<path d="M12 5v14M5 12h14"/>',
    refresh: '<path d="M21 12a9 9 0 1 1-3-6.7L21 8"/><path d="M21 3v5h-5"/>',
    down: '<path d="M6 9l6 6 6-6"/>',
    google: '<circle cx="12" cy="12" r="8.5"/><path d="M12 11.5h8.5"/>',
    minus_circle: '<circle cx="12" cy="12" r="9"/><path d="M8 12h8"/>',
    minus: '<path d="M6 12h12"/>',
    lock: '<rect x="5" y="11" width="14" height="10" rx="2"/><path d="M8 11V8a4 4 0 0 1 8 0v3"/>',
    more: '<circle cx="12" cy="5" r="1"/><circle cx="12" cy="12" r="1"/><circle cx="12" cy="19" r="1"/>',
    # Network tabs (ACCESS-V3): what a rule's source or destination is, and the drawer's marks.
    alias: '<path d="M20 12l-8 8-9-9V3h8z"/><circle cx="7.5" cy="7.5" r="1.5"/>',
    internet: '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18"/>',
    network: '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M3 10h18M8 4v16"/>',
    gateway: '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M3 9h18M3 14h18M9 4v5M15 9v5M9 14v6"/>',
    ban: '<circle cx="12" cy="12" r="9"/><path d="M5.6 5.6l12.8 12.8"/>',
    check: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
    close: '<path d="M6 6l12 12M18 6L6 18"/>',
    clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
    branch: '<circle cx="6" cy="6" r="2.5"/><circle cx="6" cy="18" r="2.5"/><circle cx="18" cy="18" r="2.5"/><path d="M6 8.5v7M18 15.5V9a3 3 0 0 0-3-3h-4M13 3.5L10.5 6 13 8.5"/>',
    info: '<circle cx="12" cy="12" r="9"/><path d="M12 11v5M12 8h.01"/>',
    nobody: '<circle cx="12" cy="12" r="9"/><path d="M8 12h8"/>',
    # ACCESS-PORTS: a refusal's line, and a rule's source to its targets.
    warning: '<path d="M12 3l9.5 17h-19z"/><path d="M12 10v4M12 17h.01"/>',
    # Tenants (TENANTS-LIST-V2): a protected tenant's tile, a legacy one's, and a status's marks.
    shield: '<path d="M12 3l8 3v6c0 5-3.5 7.8-8 9-4.5-1.2-8-4-8-9V6z"/>',
    lines: '<path d="M4 7h16M4 12h16M4 17h10"/>',
    alert: '<circle cx="12" cy="12" r="9"/><path d="M12 7.5v5M12 16h.01"/>',
    up: '<path d="M12 19V6M6 11l6-6 6 6"/>',
    next: '<path d="M9 6l6 6-6 6"/>',
    arrow: '<path d="M5 12h14M13 6l6 6-6 6"/>',
    # Settings (NEW-LOOK): what an integration or a secret is; cloud is the web on a tenant's page too.
    cloud: '<path d="M7 18a4 4 0 0 1-.5-8 6 6 0 0 1 11.5 1.5A3.3 3.3 0 0 1 17.5 18z"/>',
    key: '<circle cx="8" cy="15" r="4"/><path d="M11 12l8-8M16 7l3 3"/>',
    database: '<ellipse cx="12" cy="6" rx="8" ry="3"/><path d="M4 6v12c0 1.7 3.6 3 8 3s8-1.3 8-3V6M4 12c0 1.7 3.6 3 8 3s8-1.3 8-3"/>',
    # An instance's page (NEW-LOOK): its header's actions, the copy button and its Backups row.
    power: '<path d="M12 3v8M6.5 6.5a8 8 0 1 0 11 0"/>',
    wrench: '<path d="M14.5 6a4 4 0 0 0-5 5L4 16.5 7.5 20l5.5-5.5a4 4 0 0 0 5-5l-2.5 2.5-3-3z"/>',
    copy: '<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h2"/>',
    pulse: '<path d="M3 12h4l3-7 4 14 3-7h4"/>',
    history: '<path d="M3 12a9 9 0 1 0 3-6.7"/><path d="M3 4v4h4M12 8v4l3 2"/>',
    # Disks (NEW-LOOK): a volume, and a download.
    volume: '<ellipse cx="12" cy="6" rx="8" ry="3"/><path d="M4 6v12c0 1.7 3.6 3 8 3s8-1.3 8-3V6M4 12c0 1.7 3.6 3 8 3s8-1.3 8-3"/>',
    download: '<path d="M12 4v11M7.5 11l4.5 4.5 4.5-4.5M5 20h14"/>'
  }.freeze

  def icon(name, size: 20)
    paths = ICONS.fetch(name)
    tag.svg(paths.html_safe, width: size, height: size, viewBox: "0 0 24 24", fill: "none", stroke: "currentColor",
            "stroke-width": "1.8", "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": "true")
  end

  # In the foot of each dialog that opens a change, and of no other: a button without it acts at once (the owner,
  # 2026-12-27). joining: the open change that it is added to, whose approval covers it.
  def needs_approval(joining = nil) = tag.span("Needs approval#{", with change ##{joining.id}" if joining}", class: "l")

  # What each integration is called in "Set up the ESXi host first".
  INTEGRATION_NAMES = { vsphere: [ "the ", "ESXi host" ], vm_access: [ nil, "Instance access" ], backup_bucket: [ "the ", "Backup bucket" ], github_app: [ nil, "GitHub" ], opnsense: [ nil, "OPNsense" ] }.freeze

  # Why an action that uses these integrations can't be done, for its button's place, each linked to where it is set up; nil
  # when they all are.
  def needs_integrations(*keys)
    missing = keys.reject { Integration.for(_1.to_s).set_up? }
    return if missing.empty?

    links = missing.map { |key| INTEGRATION_NAMES.fetch(key).then { |article, name| safe_join([ article, link_to(name, edit_integration_path(key)) ].compact) } }
    safe_join([ "Set up ", to_sentence(links), " first" ])
  end

  # A sentence with "Settings, Integrations" in it, which then leads there.
  def with_settings_link(text)
    before, after = text.to_s.split("Settings, Integrations", 2)
    after ? safe_join([ before, link_to("Settings, Integrations", integrations_path, class: "underline"), after ]) : text
  end

  # What a list of differences is, on the instance's page and on its tenant's alike.
  def differences_words(differences) = "#{differences_state(differences)}: #{pluralize(differences.size, "difference")}"

  # The same without the count. What is on main and not applied yet was changed by nobody.
  def differences_state(differences) = changed_outside?(differences) ? "Changed outside the console" : "Not as it should be"

  def changed_outside?(differences) = differences.any? { _1["kind"] == "outside" }

  # What the console's own dialog asks before a form is sent (shared/_ask): a question, then what follows from it. button:
  # its yes, if the form's own button doesn't say it; keep: its no.
  def ask(question, says = nil, button: nil, keep: nil, danger: false, approval: false)
    { turbo_confirm: [ question, says ].compact.join(" "), ask_question: question, ask_says: says, ask_button: button, ask_keep: keep, ask_danger: danger || nil, ask_approval: approval || nil }.compact
  end

  STATUS_COLORS = { ok: "var(--color-ok)", warn: "var(--color-warn)", fail: "var(--color-fail)", off: "#80868b" }.freeze

  # Status as an icon plus words, never colour alone (FR-S.6). kind is :ok, :warn, :fail or :off (an empty ring).
  def status(kind, text)
    tag.span(class: "inline-flex items-start gap-1.5") do
      tag.svg(status_mark(kind), width: 16, height: 16, viewBox: "0 0 24 24", class: "mt-0.5 flex-none", "aria-hidden": "true") + text
    end
  end

  # The shapes inside a status icon's 24-unit box: a tick, an exclamation mark in a circle, or a warning triangle.
  def status_mark(kind)
    color = STATUS_COLORS.fetch(kind)
    case kind
    when :ok then tag.circle(cx: 12, cy: 12, r: 10, fill: color) + tag.path(d: "M7 12.5l3 3 7-7", fill: "none", stroke: "#fff", "stroke-width": "2.4", "stroke-linecap": "round", "stroke-linejoin": "round")
    when :fail then tag.circle(cx: 12, cy: 12, r: 10, fill: color) + tag.path(d: "M12 7v6M12 16.5v.5", fill: "none", stroke: "#fff", "stroke-width": "2.4", "stroke-linecap": "round")
    when :warn then tag.path(d: "M12 2.5L22.5 20.5H1.5z", fill: color) + tag.path(d: "M12 9.5v5M12 17.3v.3", fill: "none", stroke: "#202124", "stroke-width": "2.2", "stroke-linecap": "round")
    when :off then tag.circle(cx: 12, cy: 12, r: 9, fill: "none", stroke: color, "stroke-width": 2)
    end
  end

  # The area's own page, or a page under it (Activity's audit log is /activity/audit).
  def current_nav?(path_helper)
    path = public_send(path_helper)
    return true if path_helper == :activity_path && controller_name.in?(%w[change_requests change_steps runs]) # a change and a run are under Activity
    return true if path_helper == :integrations_path && request.path.start_with?("/settings/") # its other tabs too

    current_page?(path) || (path != "/" && request.path.start_with?("#{path}/"))
  end

  # Every current tenant, new ones first, as the lists' Tenant select offers them.
  def tenants = (@filter_tenants ||= Tenant.current.ordered.to_a)

  # A list's own Tenant select (PROJECT-PAGES, TENANT-RENAME): the tenant key its `tenant` query parameter names, or nil
  # for every tenant. Only known keys are accepted. Read by the lists that filter (Instances, Activity, Overview,
  # Services), never by the layout: nothing carries a chosen tenant from page to page.
  def tenant_filter(query = params) = query[:tenant].presence_in(tenants.map(&:key))

  # The choices of a list's Tenant select: All tenants, then each tenant, a legacy one as "fleet (Legacy)" beside a new
  # fleet (mockup instances-project.html), since an option can't hold the Legacy tag.
  def tenant_filter_options(selected, any: "All tenants") = options_for_select([ [ any, "" ] ] + tenants.map { [ _1.label, _1.key ] }, selected.to_s)
end
