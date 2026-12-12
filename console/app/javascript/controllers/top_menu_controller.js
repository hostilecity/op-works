import { Controller } from "@hotwired/stimulus"

// The top bar's disclosures, the bell and the account menu (TOPBAR-BELL): <details>, so they open without script, and
// with it they behave as menus. Opening one closes the other; Escape closes it and puts focus back on its summary; a
// click outside closes it. A live refresh's morph leaves it as the owner left it: the server's markup never has open,
// so the morph would otherwise close a panel being read, while the list inside still updates.
export default class extends Controller {
  connect() {
    this.outside = (event) => { if (this.element.open && !this.element.contains(event.target)) this.element.open = false }
    this.escape = (event) => {
      if (event.key !== "Escape" || !this.element.open) return
      this.element.open = false
      this.element.querySelector("summary").focus()
    }
    // A page kept in Turbo's cache comes back with its menus closed.
    this.beforeCache = () => { this.element.open = false }
    document.addEventListener("click", this.outside)
    document.addEventListener("keydown", this.escape)
    document.addEventListener("turbo:before-cache", this.beforeCache)
  }

  disconnect() {
    document.removeEventListener("click", this.outside)
    document.removeEventListener("keydown", this.escape)
    document.removeEventListener("turbo:before-cache", this.beforeCache)
  }

  // toggle: once one opens, the top bar's other menus close.
  toggled() {
    if (!this.element.open) return
    document.querySelectorAll("details[data-controller~='top-menu'][open]").forEach((menu) => { if (menu !== this.element) menu.open = false })
  }

  keep(event) {
    if (event.target === this.element && event.detail.attributeName === "open") event.preventDefault()
  }
}
