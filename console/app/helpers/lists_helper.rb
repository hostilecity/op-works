# The look every list shares (NEW-LOOK, FR-S.6; docs/mockups/README.md, "The shared look"): a row's tile, its one status, its
# arrow or its menu, and the columns' heads. The rest are partials: shared/_page_top, _page_tabs, _filter_row and _list_row, and
# for the page behind a row shared/_banner, _card, _setting and _details.
module ListsHelper
  # A row's tile. Tenants, Instances, Disks and Images have none (owner, 2026-12-26). color: :grn (it works), :blu (on its
  # way, or in ordinary use), :red (failed or nearly full), :amb (needs a look), :gry (off or no longer used); a tenant's is
  # its posture's. The colour is never the only sign: words say it too.
  def list_tile(name, color, size: 20) = tag.span(icon(name, size:), class: "ico #{color}")

  # What marks each kind of status. :run has a spinner, :off a dot; :held waits for something that isn't the owner's approval.
  STATUS_ICONS = { bad: :alert, wait: :up, warn: :warning, ok: :check, idle: :minus, held: :clock }.freeze

  # A row's one status: what it is, and beneath it whose or why. path: where it is acted on, when that isn't the row's own page.
  def list_status(kind, label, detail: nil, path: nil)
    mark = case kind
    when :run then tag.span(class: "spin", "aria-hidden": "true")
    when :off then tag.span(class: "dt", "aria-hidden": "true")
    else icon(STATUS_ICONS.fetch(kind), size: 15)
    end
    text = safe_join([ mark, tag.span(safe_join([ tag.span(label), (tag.small(with_local_times(detail)) if detail.present?) ].compact, " ")) ])
    path ? link_to(text, path, class: "stt #{kind}") : tag.span(text, class: "stt #{kind}")
  end

  # The header's tile on a page behind a row, larger than the row's.
  def page_tile(name, color) = tag.span(icon(name, size: 27), class: "ico #{color} big")

  # How full something is, as a bar. An SVG, as the page's policy allows no inline style. level: :hot (nearly full), :warm,
  # :was (as it was before its instance was stopped) or nil. The words beside it say how full, unless named says what it is of.
  def fill_bar(percent, level: nil, named: nil)
    width = "#{percent.to_f.clamp(0, 100).round(1)}%"
    spoken = named ? { role: "img", "aria-label": "#{named}: #{percent.round}% used" } : { "aria-hidden": "true" }
    tag.svg(tag.rect(width: "100%", height: "100%") + tag.rect(class: level || :on, width:, height: "100%", rx: 4), class: "ub", **spoken)
  end

  # The last nights, oldest first, each :ok, :bad or nil for one with nothing to say. words says the same to a screen reader.
  def nights(states, words:) = tag.span(safe_join(states.map { tag.i(class: _1) }), class: "nt", role: "img", "aria-label": words)

  # The columns' heads. Read by sight alone, as each row says what its parts are, unless one is a link, which sorts.
  def list_columns(css, *heads) = tag.div(safe_join(heads.map { tag.span(_1) }), class: "cols #{css}", "aria-hidden": ("true" if heads.none?(&:html_safe?)))

  # Tenants' and Instances' second line on a phone (LISTS-PHONE), in place of the columns there: what is given, apart.
  def phone_line(*parts) = tag.div(safe_join(parts.compact_blank, tag.i("·", "aria-hidden": "true")), class: "ph")

  # What more a row's status says, under its name there; .stt hides its own.
  def phone_detail(kind, detail) = (tag.div(with_local_times(detail), class: "ph why #{kind}") if detail.present?)

  # A header's button that is shorter on a phone: "Request instance" is Request there.
  def shorter_on_a_phone(first, rest) = tag.span(safe_join([ first, tag.span(" #{rest}", class: "wide") ]))

  # A row's last column: the arrow of one that only opens its page.
  def row_arrow = tag.span(icon(:next, size: 18), class: "chev", "aria-hidden": "true")

  # A row's last column: its other actions, <li>s in the block. A <details>, so it opens without script; top-menu closes
  # it as it does the top bar's, and a live refresh leaves it open.
  # id: the button's, where a dialog opened from the menu gives focus back to it.
  def row_menu(name, id: nil, &)
    tag.details(class: "mr", data: { controller: "top-menu", action: "toggle->top-menu#toggled turbo:before-morph-attribute->top-menu#keep" }) do
      tag.summary(icon(:more, size: 18), id:, "aria-label": "Actions for #{name}") + tag.ul(capture(&))
    end
  end
end
