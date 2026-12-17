import { Controller } from "@hotwired/stimulus"

// Request VM's Services step (SERVICES-MARKETPLACE): search and category chips hide the cards that don't match, and a
// ticked service ticks and locks what it needs, saying why; unticking it unlocks them. The server adds and checks the
// same dependencies, so without script the step still works on Check.
export default class extends Controller {
  static targets = ["search", "chip", "card", "box", "lock"]

  connect() {
    this.category = ""
    this.boxTargets.forEach((box) => { box.dataset.chosen = String(box.checked && !box.disabled) })
    this.lockAll()
  }

  filter() {
    const words = this.searchTarget.value.trim().toLowerCase()
    this.cardTargets.forEach((card) => {
      card.hidden = (words !== "" && !card.dataset.text.includes(words)) || (this.category !== "" && card.dataset.category !== this.category)
    })
  }

  choose(event) {
    this.category = event.currentTarget.dataset.category
    this.chipTargets.forEach((chip) => chip.toggleAttribute("aria-current", chip === event.currentTarget))
    this.filter()
  }

  pick(event) {
    event.target.dataset.chosen = String(event.target.checked)
    this.lockAll()
  }

  // Each service's dependencies, recursively, from the cards' data-needs: { needed name: title of what needs it }.
  lockAll() {
    const cards = Object.fromEntries(this.cardTargets.map((card) => [card.dataset.name, card]))
    const needed = {}
    const add = (name, by) => {
      (cards[name]?.dataset.needs || "").split(" ").filter(Boolean).forEach((dependency) => {
        if (needed[dependency]) return
        needed[dependency] = by
        add(dependency, by)
      })
    }
    this.boxTargets.filter((box) => box.dataset.chosen === "true").forEach((box) => {
      const card = box.closest("[data-service-picker-target=card]")
      add(card.dataset.name, card.dataset.title)
    })
    this.boxTargets.forEach((box) => {
      const name = box.closest("[data-service-picker-target=card]").dataset.name
      const chosen = box.dataset.chosen === "true"
      const by = chosen ? null : needed[name]
      box.disabled = Boolean(by)
      box.checked = chosen || Boolean(by)
      const lock = this.lockTargets.find((target) => target.dataset.for === name)
      if (lock) {
        lock.hidden = !by
        lock.querySelector("[data-reason]").textContent = by || ""
      }
    })
  }
}
