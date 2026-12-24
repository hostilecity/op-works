import { Controller } from "@hotwired/stimulus"

// A page's tabs, and the main menu, on a phone, where they scroll sideways: the page opens with the chosen one in view.
// Only the bar moves, never the page. Without script the bar starts at its first one.
export default class extends Controller {
  connect() {
    const chosen = this.element.querySelector("[aria-current]")
    if (!chosen) return

    const bar = this.element.getBoundingClientRect()
    const tab = chosen.getBoundingClientRect()
    if (tab.left < bar.left || tab.right > bar.right) this.element.scrollLeft += tab.left + tab.width / 2 - (bar.left + bar.width / 2)
  }
}
