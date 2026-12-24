import { Controller } from "@hotwired/stimulus"

// Add outbound rule's aliases (FR-6.5): a field that suggests them as he types and keeps the chosen ones as chips. The
// checkboxes it hides stay in the form and are what is sent; without script they are the list. The focus stays in the
// field, and the arrows move the active option, as a combobox does. An alias that has the port chosen already can't be.
export default class extends Controller {
  static targets = ["plain", "box", "field", "input", "chips", "chip", "panel", "option", "none", "clash", "said", "ports", "protocol", "alias"]

  connect() {
    if (!this.hasFieldTarget) return
    this.plainTarget.hidden = true
    this.fieldTarget.hidden = false
    this.chosen = this.boxTargets.filter((box) => box.checked).map((box) => box.value)
    this.update()
  }

  // The chips, the options' ticks and reasons, and the button, by what is chosen and the port.
  update() {
    if (!this.chosen) return
    const port = this.portsTarget.value.trim().replace(":", "-")
    const taken = (value) => JSON.parse(this.boxOf(value).dataset.held).includes(`${port}/${this.protocolTarget.value.toLowerCase()}`)
    this.boxTargets.forEach((box) => { box.checked = this.chosen.includes(box.value) })
    this.optionTargets.forEach((option) => {
      const { value } = option.dataset
      const chosen = this.chosen.includes(value)
      const off = taken(value) && !chosen
      option.setAttribute("aria-selected", chosen)
      option.classList.toggle("off", off)
      off ? option.setAttribute("aria-disabled", "true") : option.removeAttribute("aria-disabled")
      option.querySelector("[data-why]").textContent = off ? `Allowed on ${port} already` : ""
    })
    this.chipsTarget.replaceChildren(...this.chosen.map((value) => this.chip(value, taken(value))))
    this.chipsTarget.hidden = !this.chosen.length
    const clashing = this.chosen.filter(taken)
    this.clashTarget.textContent = clashing.length ? `Allowed on ${port} already: ${clashing.join(", ")}` : ""
    const submit = this.element.querySelector("button[type=submit]")
    submit.textContent = this.aliasTarget.checked && this.chosen.length > 1 ? `Add ${this.chosen.length} rules` : submit.dataset.label
  }

  chip(value, clash) {
    const chip = this.chipTarget.content.firstElementChild.cloneNode(true)
    chip.classList.toggle("bad", clash)
    chip.querySelector("span").textContent = value
    const button = chip.querySelector("button")
    button.dataset.value = value
    button.setAttribute("aria-label", `Remove ${value}`)
    return chip
  }

  remove(event) {
    this.toggle(event.currentTarget.dataset.value)
    this.inputTarget.focus()
  }

  pick(event) {
    this.choose(event.currentTarget)
  }

  choose(option) {
    if (!option || option.hasAttribute("aria-disabled")) return
    this.toggle(option.dataset.value)
    this.inputTarget.value = ""
    this.filter()
    this.activate(option)
  }

  toggle(value) {
    const had = this.chosen.includes(value)
    this.chosen = had ? this.chosen.filter((other) => other !== value) : [...this.chosen, value]
    this.saidTarget.textContent = `${value} ${had ? "removed" : "added"}, ${this.chosen.length} chosen`
    this.update()
  }

  open() {
    if (this.panelTarget.hidden) this.filter()
  }

  close() {
    this.panelTarget.hidden = true
    this.inputTarget.setAttribute("aria-expanded", "false")
    this.activate(null)
  }

  // A press on the box, its chips' buttons aside, goes to the field.
  press(event) {
    if (event.target.closest("button, [role=listbox]")) return
    this.inputTarget.focus()
    this.open()
  }

  // Closed when the focus goes on to something else, but not when the window loses it.
  left(event) {
    if (document.hasFocus() && !this.fieldTarget.contains(event.relatedTarget)) this.close()
  }

  // A press on an option leaves the focus in the field.
  keep(event) {
    event.preventDefault()
  }

  filter() {
    this.panelTarget.hidden = false
    this.inputTarget.setAttribute("aria-expanded", "true")
    const typed = this.inputTarget.value.trim().toLowerCase()
    this.optionTargets.forEach((option) => {
      const found = [...option.querySelectorAll("[data-text]")].map((text) => this.mark(text, typed))
      option.hidden = typed !== "" && !found.includes(true)
    })
    this.noneTarget.textContent = this.visible().length ? "" : "No alias matches"
    this.activate(typed ? this.visible()[0] : null)
  }

  // Marks what was typed in a name or description, and says whether it is there.
  mark(element, typed) {
    const { text } = element.dataset
    const at = typed ? text.toLowerCase().indexOf(typed) : -1
    if (at < 0) return element.replaceChildren(text), false
    const mark = document.createElement("mark")
    mark.textContent = text.slice(at, at + typed.length)
    element.replaceChildren(text.slice(0, at), mark, text.slice(at + typed.length))
    return true
  }

  key(event) {
    if (event.isComposing) return
    if (event.key === "Backspace" && !event.repeat && this.inputTarget.value === "" && this.chosen.length) return this.toggle(this.chosen.at(-1))
    if (event.key === "Enter") return this.done(event, () => this.choose(this.active)) // never sends the form
    if (event.key === "Escape" && !this.panelTarget.hidden) return this.done(event, () => this.close())
    if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return
    this.done(event, () => {
      this.open()
      const visible = this.visible()
      const at = visible.indexOf(this.active)
      const to = event.key === "ArrowDown" ? at + 1 : at < 0 ? visible.length - 1 : at - 1
      this.activate(visible[(to + visible.length) % visible.length])
    })
  }

  done(event, act) {
    event.preventDefault()
    event.stopPropagation()
    act()
  }

  activate(option) {
    this.active?.classList.remove("on")
    this.active = option
    option?.classList.add("on")
    option?.scrollIntoView({ block: "nearest" })
    option ? this.inputTarget.setAttribute("aria-activedescendant", option.id) : this.inputTarget.removeAttribute("aria-activedescendant")
  }

  visible() {
    return this.optionTargets.filter((option) => !option.hidden)
  }

  boxOf(value) {
    return this.boxTargets.find((box) => box.value === value)
  }
}
