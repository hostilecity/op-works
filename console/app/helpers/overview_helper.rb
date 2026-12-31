# The Overview (OVERVIEW-V2, OVERVIEW-STRIP, FR-1.4; mockups overview-v3*.html). What needs the owner is the bell's (NeedsYouHelper).
module OverviewHelper
  WELL = "Everything is running well".freeze

  # [how things are, or nil while the strip says what needs him; what wasn't checked, or nil]. It says that all is well only when everything was checked, lately, and no
  # check failed. What wasn't checked is said whatever the count.
  def overview_state
    under = overview_unchecked.presence
    return [ nil, under ] unless needs_you.empty?

    [ needs_you_rows.any? && under.nil? ? WELL : "Nothing needs you", under ]
  end

  # Nothing while the worker is down, which the list says first.
  def overview_unchecked
    return if needs_you_worker_down?

    unchecked = needs_you_unchecked
    failed = needs_you_failed_checks.map { |check, of| of.one? ? "The last #{check} of #{of.first} failed." : "The last #{check.pluralize} of #{needs_you_names_of(of)} failed." }
    tests = needs_you_failed_tests.map { |test| safe_join([ "The connection test of ", link_to(test.label, edit_integration_path(test)), " failed ", time_ago(test.last_checked_at), "." ]) }
    safe_join([ *tests, *failed, ("Not everything was checked lately on #{needs_you_names_of(unchecked)}." if unchecked) ].compact, " ")
  end

  OVERVIEW_MARKS = { fail: %w[bad alert], wait: %w[wait up], warn: %w[warn alert] }.freeze

  # The strip's marks, filled: the shape under the sign, and the sign.
  STRIP_MARKS = {
    fail: '<circle cx="12" cy="12" r="10" fill="#d93025"/><path d="M12 7v6M12 16.6v.4" stroke="#fff" stroke-width="2.4"/>',
    wait: '<circle cx="12" cy="12" r="10" fill="#1967d2"/><path d="M12 17V7.5M8 11.2l4-4 4 4" stroke="#fff" stroke-width="2.2"/>',
    warn: '<path d="M12 3.2 21.8 20H2.2z" fill="#f9ab00" stroke="#f9ab00" stroke-width="2"/><path d="M12 9.5v5M12 17.3v.3" stroke="#202124" stroke-width="2.2"/>',
    ok: '<circle cx="12" cy="12" r="10" fill="#188038"/><path d="M7.5 12.4l3 3 6-6.4" stroke="#fff" stroke-width="2.2"/>'
  }.transform_values(&:html_safe).freeze

  # One thing's [title, the line under it, its link's words], and its mark with its level in words.
  def overview_thing(item) = item.brief || [ item.title, item.detail, item.action ]

  def overview_mark(level)
    mark = tag.svg(STRIP_MARKS.fetch(level), class: "sev #{level}", width: 20, height: 20, viewBox: "0 0 24 24", fill: "none", "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": "true")
    safe_join([ mark, needs_you_level_words(level) ].compact)
  end

  # Every tenant with its instances, from those the bell has read already.
  def network_list = (@network_list ||= TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: needs_you_rows, services: needs_you_sources.services.values))

  # A posture's [class, icon], as Tenants has them.
  def posture_tile(posture) = TenantsHelper::TENANT_TILES.fetch(posture)

  # "56 of 96 vCPU", "1,120 of 4,000 GB": the host's totals as they were typed.
  def capacity_words(use)
    "#{number_with_delimiter(use.reserved)} of #{number_with_delimiter(use.total)} #{use.resource == :vcpus ? 'vCPU' : 'GB'}"
  end

  # A change's mark on Activity's card, by its page's status.
  CHANGE_MARKS = { "ok" => %w[ok check], "bad" => %w[bad alert], "off" => %w[off minus], "" => %w[wait up], "held" => %w[off clock] }.freeze

  def recent_mark(page)
    kind = page.status.first
    return tag.span(tag.span(class: "spin"), class: "k run", "aria-hidden": "true") if kind == "run"

    css, name = CHANGE_MARKS.fetch(kind)
    tag.span(icon(name.to_sym, size: 13), class: "k #{css}", "aria-hidden": "true")
  end

  # How long ago, for today's; else its day.
  def recent_time(time) = time > 1.day.ago ? time_ago(time) : day_time(time)
end
