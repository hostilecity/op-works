require "rails_helper"

# The parts every list shares (NEW-LOOK, FR-S.6; docs/mockups/README.md, "The shared look").
RSpec.describe ListsHelper, type: :helper do
  def html(markup) = Nokogiri::HTML.fragment(markup)

  def filter_row(**) = html(helper.render("shared/filter_row", url: "/things", id: "thing_filters", **))

  it "marks a status by its kind, always with its words, and links it when it is acted on elsewhere" do
    kinds = %i[bad wait warn ok idle run off].index_with { |kind| html(helper.list_status(kind, "Words")).at_css(".stt") }
    expect(kinds.transform_values { [ _1.name, _1["class"], _1.text.strip, _1.element_children.first["class"] || "svg" ] }).to eq(
      bad: [ "span", "stt bad", "Words", "svg" ], wait: [ "span", "stt wait", "Words", "svg" ], warn: [ "span", "stt warn", "Words", "svg" ], ok: [ "span", "stt ok", "Words", "svg" ],
      idle: [ "span", "stt idle", "Words", "svg" ], run: [ "span", "stt run", "Words", "spin" ], off: [ "span", "stt off", "Words", "dt" ]
    )
    linked = html(helper.list_status(:bad, "Backup failed", detail: "db-1", path: "/there")).at_css("a.stt.bad")
    expect([ linked["href"], linked.text, linked.at_css("small").text ]).to eq([ "/there", "Backup failed db-1", "db-1" ])
  end

  it "has a tile, an arrow, and columns' heads that are read out only when one sorts" do
    expect(html(helper.list_tile(:disks, :red)).at_css("span.ico.red > svg")["aria-hidden"]).to eq("true")
    expect(html(helper.row_arrow).at_css(".chev")["aria-hidden"]).to eq("true")
    plain, sorting = [ helper.list_columns("c-x", "Name", ""), helper.list_columns("c-x", helper.link_to("Name", "/?sort=name"), "Size") ].map { html(_1).at_css(".cols.c-x") }
    expect([ plain["aria-hidden"], plain.css("span").map(&:text), sorting["aria-hidden"], sorting.at_css("a").text ]).to eq([ "true", [ "Name", "" ], nil, "Name" ])
  end

  it "has a row's other actions in a menu that opens without script" do
    menu = html(helper.row_menu("db-1") { helper.tag.li(helper.link_to("Resize", "/resize")) }).at_css("details.mr")
    expect([ menu.at_css("summary")["aria-label"], menu.css("ul > li > a").map(&:text), menu["data-controller"] ]).to eq([ "Actions for db-1", [ "Resize" ], "top-menu" ])
  end

  it "has a header with its facts and actions, and leaves out what a page doesn't have" do
    full = html(helper.render(layout: "shared/page_top", locals: { title: "Things", facts: "2 things", facts_id: "total" }) { helper.link_to("Add", "/new") })
    expect([ full.at_css("h1").text, full.at_css("#total").text, full.at_css(".ax a").text, full.at_css(".top")["class"] ]).to eq([ "Things", "2 things", "Add", "top" ])
    bare = html(helper.render(layout: "shared/page_top", locals: { title: "Things" }) { "" })
    expect(bare.css("p, .ax")).to be_empty
    tabs = html(helper.render("shared/page_tabs", label: "Things", tabs: [ [ "One", "/one", true ], [ "Two", "/two", false ] ])).css("nav.tabs[aria-label=Things] a")
    expect(tabs.map { [ _1.text, _1["href"], _1["aria-current"] ] }).to eq([ [ "One", "/one", "page" ], [ "Two", "/two", nil ] ])
  end

  it "filters by address alone: links and selects keep each other's choice, and a button sends the selects without script" do
    row = filter_row(keep: { show: "off", sort: nil }, search: { value: "db", placeholder: "Find a thing", id: "thing_q" },
                     segments: { label: "Show", items: [ [ "All", "/things", 3, false ], [ "Off", "/things?show=off", nil, true ] ] },
                     selects: [ { name: :tenant, label: "Tenant", options: helper.options_for_select([ [ "Any tenant", "" ], %w[shop shop] ], "shop"), id: "thing_tenant" } ],
                     toggles: [ { label: "Not attached", path: "/things?free=1", count: 1, on: false, id: "free", dot: :off } ], clear: "/things")
    form = row.at_css("form#thing_filters.tools")
    expect([ form["method"], form["action"] ]).to eq([ "get", "/things" ])
    expect(form.css("input[type=hidden]").map { [ _1["name"], _1["value"] ] }).to eq([ %w[show off] ])
    expect([ form.at_css("#thing_q")["value"], form.at_css("#thing_q")["aria-label"] ]).to eq([ "db", "Find a thing" ])
    expect(form.css(".segs a").map { [ _1.text.strip, _1["aria-current"] ] }).to eq([ [ "All3", nil ], [ "Off", "true" ] ])
    expect(form.at_css("label.sel .sr-only").text).to eq("Tenant")
    expect([ form.at_css("select#thing_tenant")["data-action"], form.at_css("option[selected]")["value"] ]).to eq([ "change->autosubmit#submit", "shop" ])
    expect(form.at_css("noscript input[type=submit]")["value"]).to eq("Filter")
    expect([ form.at_css("a.clear")["href"], form.at_css("#free").text, form.at_css("#free .d")["class"] ]).to eq([ "/things", "Not attached1", "d off" ])
  end

  it "names a select by its name when it has no id of its own" do
    row = filter_row(selects: [ { name: :type, label: "Type", options: helper.options_for_select([ [ "Any type", "" ] ]) } ])
    expect(row.at_css("select")["id"]).to eq("type")
  end

  it "shows no more of a filter row than a list has" do
    row = filter_row(search: { value: nil, placeholder: "Find a thing", id: "thing_q" })
    expect(row.css("form > *").map(&:name)).to eq(%w[label])
  end

  it "has a header with the way back and a large tile, for a page behind a row, and says how many things in a tab need the owner" do
    top = html(helper.render(layout: "shared/page_top", locals: { title: "db-1", back: [ "Instances", "/instances" ], tile: helper.page_tile(:instances, :grn) }) { "" })
    expect([ top.at_css("a.back").text.strip, top.at_css("a.back")["href"], top.at_css(".top")["class"], top.at_css(".top > .ico")["class"] ]).to eq([ "Instances", "/instances", "top hv", "ico grn big" ])
    tabs = html(helper.render("shared/page_tabs", label: "db-1", tabs: [ [ "Overview", "/a", true, 0 ], [ "PostgreSQL", "/b", false, 1 ], [ "Disks", "/c", false, 2 ] ])).css("a").map(&:text)
    expect(tabs).to eq([ "Overview", "PostgreSQL1, 1 needs you", "Disks2, 2 need you" ])
  end

  it "has a banner that leads to where it is acted on, or only says what is so" do
    link = html(helper.render("shared/banner", kind: :bad, title: "Last night's backup failed", detail: "The last good one is from Tuesday.", path: "/there", go: "Look into it")).at_css("a.ask.bad")
    expect([ link["href"], link.text.squish ]).to eq([ "/there", "Last night's backup failed The last good one is from Tuesday. Look into it" ])
    said = html(helper.render("shared/banner", kind: :warn, title: "It is off")).at_css("div.ask.warn")
    expect([ said.text.squish, said["href"] ]).to eq([ "It is off", nil ])
  end

  it "has cards with settings, each one line and one action, and details that stay closed until asked for" do
    card = html(helper.render(layout: "shared/card", locals: { title: "Name", id: "name_heading", aside: "Only yours" }) { helper.render(layout: "shared/setting", locals: { title: "Hostname", state: "db-1" }) { helper.link_to("Rename", "/rename") } })
    expect([ card.at_css("section.card")["aria-labelledby"], card.at_css("h2#name_heading").text, card.at_css(".ch span").text, card.at_css(".set").text.squish, card.at_css(".set .do a").text ]).to eq(
      [ "name_heading", "Name", "Only yours", "Hostname db-1 Rename", "Rename" ]
    )
    details = html(helper.render(layout: "shared/details") { "guest" }).at_css("details.det")
    expect([ details["open"], details.at_css("summary").text, details["data-controller"] ]).to eq([ nil, "Details", "keep-open" ])
  end

  it "draws how full something is and how its nights went, saying so in words" do
    hot = html(helper.fill_bar(94.3, level: :hot, named: "System disk")).at_css("svg.ub")
    expect([ hot["aria-label"], hot.css("rect").last["class"], hot.css("rect").last["width"], hot["style"] ]).to eq([ "System disk: 94% used", "hot", "94.3%", nil ])
    expect(html(helper.fill_bar(140)).at_css("svg").then { [ _1["aria-hidden"], _1.css("rect").last["width"] ] }).to eq([ "true", "100%" ])
    expect(html(helper.nights([ :ok, nil, :bad ], words: "3 nights: 1 failed")).at_css(".nt").then { [ _1["aria-label"], _1.css("i").map { |night| night["class"] } ] }).to eq([ "3 nights: 1 failed", [ "ok", nil, "bad" ] ])
  end
end
