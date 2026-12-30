import { Controller } from "@hotwired/stimulus"

// On a form that installs services (SERVICE-REACH): of what they must reach out of their tenant, shows what the choices made now
// need, and in place of the button why their rules can't be added. The server draws every row once and checks them all again, so
// without script the rows are those of the form as it was drawn.
//
// services: those the form installs whatever is chosen; else those ticked. The part is fetched again after a sync of the aliases:
// what was ticked and chosen in it is put back.
export default class extends Controller {
  static targets = ["part", "row", "tick", "alias", "allowed", "inPlace", "busy", "send", "slot", "held"]
  static values = { services: Array }

  initialize() {
    this.kept = new Map()
  }

  connect() {
    this.changed = () => this.update()
    this.element.addEventListener("change", this.changed)
    this.update()
  }

  disconnect() {
    this.element.removeEventListener("change", this.changed)
  }

  partTargetConnected() {
    this.tickTargets.forEach((box) => { if (this.kept.has(box.dataset.key)) box.checked = this.kept.get(box.dataset.key) === true })
    this.aliasTargets.forEach((list) => { if (typeof this.kept.get(list.dataset.key) === "string") list.value = this.kept.get(list.dataset.key) })
    this.update()
  }

  // Why nothing can be added now came with the part, where another tunnel may be chosen (online_controller.js): it goes to the button's place.
  heldTargetConnected(held) {
    if (!this.hasSlotTarget) return
    this.slotTarget.replaceChildren(held.content.cloneNode(true))
    this.sendTargets.forEach((button) => { button.hidden = false })
    this.update()
  }

  ticked(event) {
    const field = event.target
    this.kept.set(field.dataset.key, field.type === "checkbox" ? field.checked : field.value)
  }

  update() {
    if (!this.hasPartTarget) return
    const chosen = this.chosen()
    let open = false, adds = false, held = false
    this.rowTargets.forEach((row) => {
      const needs = this.needed(JSON.parse(row.dataset.needs), chosen)
      const required = needs.some((need) => !need.optional)
      const before = row.dataset.was
      row.dataset.was = needs.length === 0 ? "hidden" : String(required)
      row.hidden = needs.length === 0
      if (row.hidden) return
      open = true
      row.classList.toggle("needed", required)
      row.querySelector("[data-why]").textContent = (needs.find((need) => !need.optional) || needs[0]).why
      const box = row.querySelector("[data-reach-target=tick]")
      // Ticked when a choice makes it needed, unless it was ticked or unticked by hand. Not as the page opens: that is the server's.
      if (box && before && before !== row.dataset.was && !this.kept.has(box.dataset.key)) box.checked = required
      const list = row.querySelector("[data-reach-target=alias]")
      adds ||= Boolean(box?.checked || list?.value)
      held ||= required && "held" in row.dataset
    })
    this.partTarget.hidden = !open
    this.allowedTarget.hidden = !adds
    const names = JSON.parse(this.inPlaceTarget.dataset.rows).filter((row) => this.needed(row.needs, chosen).length > 0).map((row) => row.name)
    this.inPlaceTarget.hidden = names.length === 0
    this.inPlaceTarget.textContent = `In place already: ${[...new Set(names)].join(", ")}.`
    if (!this.hasBusyTarget) return
    this.busyTarget.hidden = !held
    this.sendTargets.forEach((button) => { button.hidden = held })
  }

  // The services the form installs now, each with the choices that a need may be about: { postgres: {}, backup_agent: { method: "pg_dump" } }.
  chosen() {
    const boxes = [...this.element.querySelectorAll("input[type=checkbox][name*='[selected][']")]
    const names = this.hasServicesValue ? this.servicesValue : boxes.filter((box) => box.checked).map((box) => box.name.match(/\[selected\]\[(\w+)\]/)[1])
    const chosen = Object.fromEntries(names.map((name) => [name, {}]))
    const backups = this.element.querySelector("input[name$='[backups][method]']:checked, select[name$='[backups][choice]']")
    const method = backups?.value.split(":")[0]
    if (backups && "postgres" in chosen && method !== "none") chosen.backup_agent = { method }
    else if (backups) delete chosen.backup_agent
    return chosen
  }

  needed(needs, chosen) {
    return needs.filter((need) => need.service in chosen && Object.entries(need.when).every(([input, value]) => chosen[need.service][input] === value))
  }
}
