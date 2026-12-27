import { Controller } from "@hotwired/stimulus"

// Request instance's Services step (SERVICES-MARKETPLACE, REQUEST-STEPS): search and category chips hide the cards that
// don't match, and a ticked service ticks and locks what it needs, saying why; unticking it unlocks them. The server adds
// and checks the same dependencies, so without script they show after Continue.
export default class extends Controller {
  static targets = ["search", "chip", "card", "box", "lock", "words"]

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

  // Enter in the search isn't Continue.
  stay(event) {
    event.preventDefault()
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

  // Each service's dependencies, recursively, from the cards' data-needs: { needed name: titles of what needs it }.
  lockAll() {
    const cards = Object.fromEntries(this.cardTargets.map((card) => [card.dataset.name, card]))
    const needed = {}
    const add = (name, by) => {
      (cards[name]?.dataset.needs || "").split(" ").filter(Boolean).forEach((dependency) => {
        if (needed[dependency]?.includes(by)) return
        needed[dependency] = [...(needed[dependency] || []), by]
        add(dependency, by)
      })
    }
    this.boxTargets.filter((box) => box.dataset.chosen === "true").forEach((box) => {
      const card = box.closest("[data-service-picker-target=card]")
      add(card.dataset.name, card.dataset.title)
    })
    this.boxTargets.forEach((box) => {
      if (box.closest(".gated")) return // the instance's system doesn't have it
      const name = box.closest("[data-service-picker-target=card]").dataset.name
      const chosen = box.dataset.chosen === "true"
      const by = chosen ? null : needed[name]
      box.disabled = Boolean(by)
      box.checked = chosen || Boolean(by)
      const lock = this.lockTargets.find((target) => target.dataset.for === name)
      if (lock) lock.hidden = !by
      const words = this.wordsTargets.find((target) => target.dataset.for === name)
      if (words) words.textContent = by ? `Needed to run ${this.listed(by)}.` : words.dataset.short
    })
  }

  // As Rails' to_sentence: "A", "A and B", "A, B, and C".
  listed(titles) {
    if (titles.length < 3) return titles.join(" and ")
    return `${titles.slice(0, -1).join(", ")}, and ${titles.at(-1)}`
  }
}
