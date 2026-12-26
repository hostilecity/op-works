import { Controller } from "@hotwired/stimulus"

// The hostname's domain (HOSTNAME-FIELD, mockups request-steps-hostname.html). The select stays in the form and is what is
// sent; this puts a row in its place, which opens the list inside the box. In the list the focus stays in the search (or,
// with few domains, on the list), and the arrows move the active option, as a combobox does.
export default class extends Controller {
  static targets = ["select", "row", "shown", "panel", "search", "list", "group", "option", "more", "none"]

  connect() {
    const bad = this.selectTarget.hasAttribute("autofocus")
    this.selectTarget.hidden = true
    this.rowTarget.hidden = false
    this.show()
    if (bad) this.rowTarget.focus()
  }

  show() {
    const value = this.selectTarget.value
    this.shownTarget.textContent = value ? `.${value}` : "Choose a domain"
    this.rowTarget.classList.toggle("unset", !value)
    this.optionTargets.forEach((option) => option.setAttribute("aria-selected", option.dataset.value === value))
  }

  toggle() {
    this.panelTarget.hidden ? this.open() : this.close()
  }

  open() {
    const chosen = this.chosen()
    this.all = !this.hasMoreTarget || chosen?.hasAttribute("data-later") === true
    if (this.hasSearchTarget) this.searchTarget.value = ""
    this.panelTarget.hidden = false
    this.opened(true)
    this.filter()
    this.field().focus()
    // With no search, the list itself has the focus, so it shows where: on the first, until one is chosen.
    this.activate(chosen || (this.hasSearchTarget ? null : this.visible()[0]))
  }

  // focus: whether it goes back to the row.
  close(focus = true) {
    this.panelTarget.hidden = true
    this.opened(false)
    this.activate(null)
    if (focus) this.rowTarget.focus()
  }

  opened(yes) {
    this.element.classList.toggle("open", yes)
    this.rowTarget.setAttribute("aria-expanded", yes)
  }

  // Closed when the focus goes on to something else, but not when the window loses it.
  left(event) {
    if (this.panelTarget.hidden || !event.relatedTarget) return
    if (!this.panelTarget.contains(event.relatedTarget) && event.relatedTarget !== this.rowTarget) this.close(false)
  }

  filter() {
    const typed = this.hasSearchTarget ? this.searchTarget.value.trim().toLowerCase().replace(/^\./, "") : ""
    this.optionTargets.forEach((option) => {
      const at = option.dataset.value.indexOf(typed)
      option.hidden = typed ? at < 0 : !this.all && option.hasAttribute("data-later")
      this.mark(option, at, typed.length)
    })
    this.groupTargets.forEach((group) => { group.hidden = !group.querySelector("[role=option]:not([hidden])") })
    if (this.hasMoreTarget) this.moreTarget.hidden = this.all || typed !== ""
    this.noneTarget.textContent = this.visible().length ? "" : "No domain matches"
    this.activate(typed ? this.visible()[0] : null)
  }

  mark(option, at, length) {
    const text = option.firstElementChild
    const value = option.dataset.value
    if (!length || at < 0) return text.replaceChildren(value)
    const mark = document.createElement("mark")
    mark.textContent = value.slice(at, at + length)
    text.replaceChildren(value.slice(0, at), mark, value.slice(at + length))
  }

  more() {
    const next = this.optionTargets.find((option) => option.hidden)
    this.all = true
    this.filter()
    this.field().focus()
    this.activate(next)
  }

  key(event) {
    if (event.key === "Escape") return this.done(event, () => this.close())
    if (event.target === this.moreTargets[0]) return
    if (event.key === "Enter") return this.done(event, () => this.active && this.choose(this.active))
    const visible = this.visible()
    const at = visible.indexOf(this.active)
    const to = { ArrowDown: at + 1, ArrowUp: at < 0 ? visible.length - 1 : at - 1 }[event.key]
    if (to !== undefined) return this.done(event, () => this.activate(visible[(to + visible.length) % visible.length]))
    if (this.hasSearchTarget) return // the rest is typing
    if (event.key === " ") return this.done(event, () => this.active && this.choose(this.active))
    if (event.key === "Home" || event.key === "End") return this.done(event, () => this.activate(visible.at(event.key === "Home" ? 0 : -1)))
    if (event.key.length === 1) this.activate(visible.find((option) => option.dataset.value.startsWith(event.key.toLowerCase())) || this.active)
  }

  done(event, act) {
    event.preventDefault()
    event.stopPropagation()
    act()
  }

  // A press on an option leaves the focus where it is.
  keep(event) {
    event.preventDefault()
  }

  pick(event) {
    this.choose(event.currentTarget)
  }

  choose(option) {
    this.selectTarget.value = option.dataset.value
    this.selectTarget.dispatchEvent(new Event("change", { bubbles: true })) // its error goes
    this.show()
    this.close()
  }

  activate(option) {
    this.active?.classList.remove("on")
    this.active = option
    option?.classList.add("on")
    option?.scrollIntoView({ block: "nearest" })
    option ? this.field().setAttribute("aria-activedescendant", option.id) : this.field().removeAttribute("aria-activedescendant")
  }

  field() {
    return this.hasSearchTarget ? this.searchTarget : this.listTarget
  }

  chosen() {
    return this.optionTargets.find((option) => option.dataset.value === this.selectTarget.value)
  }

  visible() {
    return this.optionTargets.filter((option) => !option.hidden)
  }
}
