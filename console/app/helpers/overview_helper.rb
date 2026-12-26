# The Overview (OVERVIEW-V2, FR-1.4; mockups overview-v2*.html). What needs the owner is the bell's (NeedsYouHelper).
module OverviewHelper
  # Eight show, then Show more; a phone's stylesheet shows four of them.
  SHOWN = 8
  SHOWN_ON_PHONE = 4

  # [the heading, the line under it or nil]. It says that all is well only when everything was checked, lately, and no
  # check failed. What wasn't checked is said whatever the count.
  def overview_heading
    count = needs_you.count
    under = overview_unchecked.presence
    return [ "#{pluralize(count, 'thing')} #{count == 1 ? 'needs' : 'need'} you", under ] if count.positive?

    [ needs_you_rows.any? && under.nil? ? "Everything is running well" : "Nothing needs you", under ]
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

  # One thing's [title, the line under it, its link's words], and its mark with its level in words.
  def overview_thing(item) = item.brief || [ item.title, item.detail, item.action ]

  def overview_mark(level)
    css, name = OVERVIEW_MARKS.fetch(level)
    tag.span(safe_join([ icon(name.to_sym, size: 16), needs_you_level_words(level) ].compact), class: "q #{css}")
  end

  # Every tenant and its connections, from the instances the bell has read already.
  def overview_network = (@overview_network ||= NetworkMap.new(network_list))

  def network_list = (@network_list ||= TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: needs_you_rows, services: needs_you_sources.services.values))

  # A posture's [class, icon], as Tenants has them.
  def posture_tile(posture) = TenantsHelper::TENANT_TILES.fetch(posture)

  def network_card_path(card) = card.tenant ? tenant_page_path(card.tenant) : instances_path

  def network_card_names(card) = card.places.empty? ? "No instances#{' yet' unless card.legacy?}" : tenant_names(card)

  TERABYTE = 1024

  # "56 of 96 vCPU", "1.7 of 4 TB".
  def capacity_words(use)
    return "#{use.reserved} of #{use.total} vCPU" if use.resource == :vcpus
    return "#{use.reserved} of #{use.total} GB" if use.total < TERABYTE

    "#{[ use.reserved, use.total ].map { number_with_precision(_1.to_f / TERABYTE, precision: 1, strip_insignificant_zeros: true) }.join(' of ')} TB"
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
