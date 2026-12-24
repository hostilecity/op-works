require "rails_helper"

# The bars that scroll sideways on a phone (tab_bar_controller.js): a page's tabs (shared/_page_tabs) and the main menu.
RSpec.describe "Tab bars", type: :system do
  let!(:instance) do
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on", observed_at: Time.current)
  end

  before { sign_in_in_browser }

  def expect_chosen_in_view(address, width, *bars)
    page.current_window.resize_to(width, 844)
    visit address
    bars.each do |bar|
      expect(page).to have_css("#{bar} [aria-current]")
      wrong = page.evaluate_script(<<~JS, bar)
        ((css) => { const bar = document.querySelector(css).getBoundingClientRect(), chosen = document.querySelector(`${css} [aria-current]`).getBoundingClientRect();
                    return [chosen.left < bar.left - 1 && "cut off on the left", chosen.right > bar.right + 1 && "cut off on the right", scrollY > 0 && "the page moved"].filter(Boolean) })(arguments[0])
      JS
      expect(wrong).to be_empty, "#{address}, #{bar} at #{width} px: #{wrong.join(', ')}"
    end
  end

  it "open with all of the chosen one in view on a phone, and the page at its top" do
    menu = "nav[aria-label=Main]"
    visit instance_path(instance)
    tabs, pages = [ ".tabs a", "#{menu} a" ].map { |links| page.all(links).map { _1["href"] } }
    expect([ tabs.size, pages.size ]).to all(be > 3)
    [ 320, 390 ].each do |width|
      pages.each { expect_chosen_in_view(_1, width, menu) }
      tabs.each { expect_chosen_in_view(_1, width, menu, ".tabs") }
    end
    expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 390
    expect_chosen_in_view(pages.last, 1400, menu)
  end
end
