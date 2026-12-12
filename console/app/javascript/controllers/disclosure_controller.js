import { Controller } from "@hotwired/stimulus"

// A row's actions on Instances (INSTANCES-TABLE): a button that shows and hides its list, saying so with
// aria-expanded. The list is placed beside the button with fixed positioning, so the table's scrolling box never
// clips it; Escape, a click elsewhere, focus leaving it, scrolling or resizing closes it.
export default class extends Controller {
  static targets = ["button", "menu"]

  connect() {
    this.close = this.close.bind(this)
    this.outside = (event) => { if (!this.element.contains(event.target)) this.close() }
    this.escape = (event) => { if (event.key === "Escape" && this.open) { this.close(); this.buttonTarget.focus() } }
    // Tabbing past the last action closes the list too, so it never floats open behind the focus.
    this.leave = (event) => { if (this.open && !this.element.contains(event.relatedTarget)) this.close() }
    this.element.addEventListener("focusout", this.leave)
  }

  disconnect() {
    this.element.removeEventListener("focusout", this.leave)
    this.close()
  }

  get open() {
    return this.buttonTarget.getAttribute("aria-expanded") === "true"
  }

  toggle() {
    this.open ? this.close() : this.show()
  }

  show() {
    this.buttonTarget.setAttribute("aria-expanded", "true")
    this.menuTarget.hidden = false
    const button = this.buttonTarget.getBoundingClientRect()
    const menu = this.menuTarget.getBoundingClientRect()
    const below = button.bottom + 4 + menu.height <= window.innerHeight
    this.menuTarget.style.top = `${below ? button.bottom + 4 : Math.max(4, button.top - 4 - menu.height)}px`
    this.menuTarget.style.left = `${Math.max(4, button.right - menu.width)}px`
    document.addEventListener("click", this.outside)
    document.addEventListener("keydown", this.escape)
    window.addEventListener("scroll", this.close, true)
    window.addEventListener("resize", this.close)
  }

  close() {
    if (!this.hasButtonTarget) return
    this.buttonTarget.setAttribute("aria-expanded", "false")
    this.menuTarget.hidden = true
    document.removeEventListener("click", this.outside)
    document.removeEventListener("keydown", this.escape)
    window.removeEventListener("scroll", this.close, true)
    window.removeEventListener("resize", this.close)
  }
}
