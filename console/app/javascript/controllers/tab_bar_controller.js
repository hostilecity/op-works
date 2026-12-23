import { Controller } from "@hotwired/stimulus"

// An instance's tabs on a phone, where the bar scrolls sideways: the page opens with its chosen tab in view. Only the bar
// moves, never the page. Without script the bar starts at its first tab, as before.
export default class extends Controller {
  connect() {
    const chosen = this.element.querySelector("[aria-current]")
    if (!chosen) return

    const bar = this.element.getBoundingClientRect()
    const tab = chosen.getBoundingClientRect()
    if (tab.left < bar.left || tab.right > bar.right) this.element.scrollLeft += tab.left + tab.width / 2 - (bar.left + bar.width / 2)
  }
}
