import { Controller } from "@hotwired/stimulus"

// A drawer's search box (ACCESS-V3): hides the choices whose words don't hold what's typed, and a group left empty.
export default class extends Controller {
  static targets = ["input", "item", "group"]

  filter() {
    const words = this.inputTarget.value.trim().toLowerCase()
    this.itemTargets.forEach((item) => { item.hidden = words !== "" && !item.dataset.text.includes(words) })
    this.groupTargets.forEach((group) => {
      const items = group.querySelectorAll("[data-pick-filter-target=item]")
      group.classList.toggle("hidden", items.length > 0 && [...items].every((item) => item.hidden))
    })
  }
}
