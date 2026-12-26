# axe-core (QA-ACCESSIBILITY), run in the page as it is shown: WCAG 2.2 A and AA, and that a control's name has the words
# shown on it, which axe leaves out unless asked. Contrast is measured apart: where something lies over the text, as a list
# row's own link does, or in a select's background, as its arrow is, axe only says that it can't tell. So both are out of
# the way meanwhile, and in a row or a select what axe still can't tell counts as a problem. Elsewhere it doesn't: axe can't
# tell either of a menu scrolled out of view, or of a dialog's text over the page, though nothing is wrong with them.
module Accessibility
  AXE = File.read(File.join(Gem.loaded_specs.fetch("axe-core-api").full_gem_path, "node_modules/axe-core/axe.min.js")).freeze
  OPTIONS = { runOnly: { type: "tag", values: %w[wcag2a wcag2aa wcag21a wcag21aa wcag22aa] }, rules: { "label-content-name-mismatch" => { enabled: true }, "color-contrast" => { enabled: false } }, resultTypes: [ "violations" ] }.freeze
  CONTRAST = { runOnly: { type: "rule", values: [ "color-contrast" ] }, resultTypes: %w[violations incomplete] }.freeze
  FOUND = <<~JS.freeze
    const [options, contrast, done] = arguments
    const said = (results) => results.flatMap(({ id, nodes }) => nodes.map((node) => `${id}: ${node.html.slice(0, 160)} (${node.failureSummary.split("\\n").slice(1).join(" ").trim().slice(0, 220)})`))
    const cleared = new CSSStyleSheet()
    cleared.replaceSync(".hit { display: none !important } select { background-image: none !important }")
    const counts = ({ target }) => document.querySelector(target.at(-1))?.closest(".tn, select")
    const measure = async () => {
      const all = await axe.run(document, options)
      document.adoptedStyleSheets = [cleared]
      const { violations, incomplete } = await axe.run(document, contrast)
      document.adoptedStyleSheets = []
      incomplete.forEach((rule) => { rule.nodes = rule.nodes.filter(counts) })
      return [...said(all.violations), ...said(violations), ...said(incomplete)]
    }
    measure().then(done, (error) => done([`axe stopped: ${error}`]))
  JS

  def accessibility_problems
    page.execute_script(AXE)
    page.evaluate_async_script(FOUND, OPTIONS, CONTRAST)
  end
end

RSpec.configure { _1.include Accessibility, type: :system }
