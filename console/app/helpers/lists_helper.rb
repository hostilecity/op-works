# The look every list shares (NEW-LOOK, FR-S.6; docs/mockups/README.md, "The shared look"): a row's tile, its one status, its
# arrow or its menu, and the columns' heads. The rest are partials: shared/_page_top, _page_tabs, _filter_row and _list_row.
module ListsHelper
  # A row's tile. color: :grn (it works), :blu (on its way, or in ordinary use), :red (failed or nearly full), :amb (needs
  # a look), :gry (off or no longer used); a tenant's is its posture's. The colour is never the only sign: words say it too.
  def list_tile(name, color, size: 20) = tag.span(icon(name, size:), class: "ico #{color}")

  # What marks each kind of status. :run has a spinner, :off a dot.
  STATUS_ICONS = { bad: :alert, wait: :up, warn: :warning, ok: :check, idle: :minus }.freeze

  # A row's one status: what it is, and beneath it whose or why. path: where it is acted on, when that isn't the row's own page.
  def list_status(kind, label, detail: nil, path: nil)
    mark = case kind
    when :run then tag.span(class: "spin", "aria-hidden": "true")
    when :off then tag.span(class: "dt", "aria-hidden": "true")
    else icon(STATUS_ICONS.fetch(kind), size: 15)
    end
    text = safe_join([ mark, tag.span(safe_join([ label, (tag.small(detail) if detail.present?) ].compact, " ")) ])
    path ? link_to(text, path, class: "stt #{kind}") : tag.span(text, class: "stt #{kind}")
  end

  # The columns' heads. Read by sight alone, as each row says what its parts are, unless one is a link, which sorts.
  def list_columns(css, *heads) = tag.div(safe_join(heads.map { tag.span(_1) }), class: "cols #{css}", "aria-hidden": ("true" if heads.none?(&:html_safe?)))

  # A row's last column: the arrow of one that only opens its page.
  def row_arrow = tag.span(icon(:next, size: 18), class: "chev", "aria-hidden": "true")

  # A row's last column: its other actions, <li>s in the block. A <details>, so it opens without script; top-menu closes
  # it as it does the top bar's, and a live refresh leaves it open.
  def row_menu(name, &)
    tag.details(class: "mr", data: { controller: "top-menu", action: "toggle->top-menu#toggled turbo:before-morph-attribute->top-menu#keep" }) do
      tag.summary(icon(:more, size: 18), "aria-label": "Actions for #{name}") + tag.ul(capture(&))
    end
  end
end
