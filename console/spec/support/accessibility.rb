# axe-core (QA-ACCESSIBILITY), run in the page as it is shown: WCAG 2.2 A and AA, and that a control's name has the words
# shown on it, which axe leaves out unless asked.
module Accessibility
  AXE = File.read(File.join(Gem.loaded_specs.fetch("axe-core-api").full_gem_path, "node_modules/axe-core/axe.min.js")).freeze
  OPTIONS = { runOnly: { type: "tag", values: %w[wcag2a wcag2aa wcag21a wcag21aa wcag22aa] }, rules: { "label-content-name-mismatch" => { enabled: true } }, resultTypes: [ "violations" ] }.freeze
  FOUND = <<~JS.freeze
    const [options, done] = arguments
    axe.run(document, options).then(({ violations }) => done(violations.flatMap(({ id, nodes }) => nodes.map((node) => `${id}: ${node.html.slice(0, 160)} (${node.failureSummary.split("\\n").slice(1).join(" ").trim().slice(0, 220)})`))),
                                    (error) => done([`axe stopped: ${error}`]))
  JS

  def accessibility_problems
    page.execute_script(AXE)
    page.evaluate_async_script(FOUND, OPTIONS)
  end
end

RSpec.configure { _1.include Accessibility, type: :system }
