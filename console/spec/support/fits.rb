# Whether a list's page (NEW-LOOK) fits at every width: nothing makes the page scroll sideways, leaves its row, or runs into
# the next column. The tabs may scroll on their own.
module Fits
  WIDTHS = [ 320, 390, 600, 760, 761, 960, 961, 1024, 1100, 1101, 1200, 1201, 1280, 1366, 1400, 2000 ].freeze

  OUT_OF_PLACE = <<~JS.freeze
    (() => {
      const wrong = [], page = document.querySelector(".tl").getBoundingClientRect()
      const seen = (part) => part.getClientRects().length && !part.closest(".sr-only, .tabs, .mr ul")
      if (document.documentElement.scrollWidth > innerWidth) wrong.push(`the page is ${document.documentElement.scrollWidth} px wide`)
      for (const part of document.querySelectorAll(".tl *")) if (seen(part) && part.getBoundingClientRect().right > page.right + 1) wrong.push(`${part.tagName} ${part.className} is cut off`)
      for (const row of document.querySelectorAll(".tl .tn")) {
        const box = row.getBoundingClientRect(), parts = [...row.children].filter((part) => !part.matches(".hit") && seen(part))
        for (const part of parts) for (const inner of [part, ...part.querySelectorAll("*")]) if (seen(inner) && inner.getBoundingClientRect().right > box.right + 1) wrong.push(`${part.className} leaves its row`)
        if (getComputedStyle(row).display == "grid" && !(row.closest(".rows") && window.innerWidth <= 960)) parts.slice(1).forEach((part, i) => {
          const before = Math.max(...[...parts[i].querySelectorAll("*")].filter(seen).map((each) => each.getBoundingClientRect().right))
          if (before > part.getBoundingClientRect().left + 1) wrong.push(`${parts[i].className} runs into ${part.className}`)
        })
      }
      return [...new Set(wrong)]
    })()
  JS

  # On a phone a compact row's parts are stacked: its name, its status and its menu or arrow stay beside each other.
  def rows_apart?(width)
    page.driver.browser.resize(width:, height: 844)
    page.evaluate_script(<<~JS)
      [...document.querySelectorAll(".rows .tn")].every(row => {
        const [name, said, end] = ["strong", ".stt > span > span", ".mr, .chev"].map(part => row.querySelector(part).getBoundingClientRect())
        return name.right <= said.left && said.right <= end.left
      })
    JS
  end

  def expect_to_fit
    found = WIDTHS.index_with do |width|
      page.driver.browser.resize(width:, height: 900)
      page.evaluate_script(OUT_OF_PLACE)
    end
    expect(found.reject { |_, wrong| wrong.empty? }).to eq({})
  ensure
    page.driver.browser.resize(width: 1400, height: 900)
  end
end

RSpec.configure { _1.include Fits, type: :system }
