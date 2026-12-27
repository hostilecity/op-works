import { Controller } from "@hotwired/stimulus"

// The top bar's search (FIND-ANYTHING): lists what matches under the box while typing. Enter opens the first; the arrow
// keys move through the list, whose links have real focus, so a screen reader reads each as a link; Escape closes it.
// / and Cmd+K or Ctrl+K open it from anywhere but a field or a dialog, and close the bell and the account menu. On a phone the box is behind a button.
const WAIT_MS = 150

export default class extends Controller {
  static targets = ["form", "box", "found", "said", "opener"]
  static values = { url: String }

  connect() {
    this.shortcut = (event) => this.pressed(event)
    this.outside = (event) => { if (!this.element.contains(event.target)) this.hide() }
    this.beforeCache = () => this.close() // a page kept in Turbo's cache comes back with its search closed
    document.addEventListener("keydown", this.shortcut)
    document.addEventListener("click", this.outside)
    document.addEventListener("focusin", this.outside)
    document.addEventListener("turbo:before-cache", this.beforeCache)
    if (this.showing) this.openerTarget.setAttribute("aria-label", "Close search")
  }

  disconnect() {
    this.stop()
    document.removeEventListener("keydown", this.shortcut)
    document.removeEventListener("click", this.outside)
    document.removeEventListener("focusin", this.outside)
    document.removeEventListener("turbo:before-cache", this.beforeCache)
  }

  get text() { return this.boxTarget.value.trim() }

  get showing() { return this.element.classList.contains("finding") }

  get links() { return this.foundTarget.hidden ? [] : [...this.foundTarget.querySelectorAll("a")] }

  pressed(event) {
    if (event.defaultPrevented || event.isComposing || event.altKey || document.querySelector("dialog[open]")) return
    const command = (event.metaKey || event.ctrlKey) && !event.shiftKey && event.key.toLowerCase() === "k"
    const slash = event.key === "/" && !event.metaKey && !event.ctrlKey && !event.target.closest?.("input, textarea, select, [contenteditable]")
    if (!command && !slash) return
    event.preventDefault()
    this.show()
  }

  show() {
    document.querySelectorAll("details[data-controller~='top-menu'][open]").forEach((menu) => { menu.open = false })
    this.element.classList.add("finding")
    this.openerTarget.setAttribute("aria-label", "Close search")
    this.boxTarget.focus()
    this.boxTarget.select()
  }

  toggle(event) {
    event.preventDefault()
    if (!this.showing) return this.show()
    this.close()
    this.openerTarget.focus()
  }

  close() {
    this.stop()
    this.boxTarget.value = ""
    this.element.classList.remove("finding")
    this.openerTarget.setAttribute("aria-label", "Search")
    this.clear()
  }

  typed() {
    if (this.text === this.asked && this.foundTarget.childElementCount) return this.reveal()
    this.stop()
    if (this.text.length < 2) return this.clear()
    this.timer = setTimeout(() => this.look(), WAIT_MS)
  }

  // What came back for an earlier text is never shown. One that fails leaves the form: Enter opens the page. False when more
  // was typed meanwhile, which looks again.
  async look() {
    this.stop()
    const text = this.text
    const request = this.request = new AbortController()
    try {
      const answer = await fetch(`${this.urlValue}?${new URLSearchParams({ q: text })}`, { signal: request.signal, credentials: "same-origin" })
      if (!answer.ok || answer.redirected) return this.clear()
      const page = new DOMParser().parseFromString(await answer.text(), "text/html")
      if (request.signal.aborted) return false
      this.foundTarget.replaceChildren(...page.body.children)
      this.asked = text
      this.reveal()
      const count = Number(this.foundTarget.firstElementChild?.dataset.count)
      this.saidTarget.textContent = count === 0 ? "Nothing found" : `${count} found`
    } catch (error) {
      if (request.signal.aborted) return false
      this.clear()
    } finally {
      if (this.request === request) this.request = null
    }
  }

  // Enter: the first that was found. What was just typed is looked for first.
  async open(event) {
    event.preventDefault()
    if (this.text.length < 2) return
    if (this.asked !== this.text && await this.look() === false) return
    const first = this.asked === this.text && this.foundTarget.querySelector("a")
    if (first) return first.click()
    if (this.asked === this.text) return this.reveal()
    window.location.assign(`${this.formTarget.action}?${new URLSearchParams({ q: this.text })}`) // it couldn't be read here: the page has it, or says why
  }

  key(event) {
    if (!this.formTarget.contains(event.target)) return
    if (event.key === "Escape") {
      event.preventDefault()
      const listed = !this.foundTarget.hidden
      this.boxTarget.focus()
      if (listed) this.hide()
      else {
        this.close()
        if (this.openerTarget.offsetParent) this.openerTarget.focus() // a phone's box is hidden now
      }
    } else if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      const at = this.links.indexOf(document.activeElement)
      if (!this.links.length || (at < 0 && event.key === "ArrowUp")) return
      event.preventDefault()
      const to = at + (event.key === "ArrowDown" ? 1 : -1)
      if (to < 0) this.boxTarget.focus()
      else this.links[Math.min(to, this.links.length - 1)].focus()
    }
  }

  // A live refresh leaves the search as it is while it is open or something is typed in it.
  keep(event) {
    const { target, detail } = event
    const used = this.showing || this.text || !this.foundTarget.hidden
    if (used && (target === this.formTarget || (target === this.element && detail.attributeName === "class") || (target === this.openerTarget && detail.attributeName === "aria-label"))) event.preventDefault()
  }

  reveal() { this.foundTarget.hidden = false }

  hide() { this.foundTarget.hidden = true }

  clear() {
    this.asked = null
    this.foundTarget.replaceChildren()
    this.saidTarget.textContent = ""
    this.hide()
  }

  stop() {
    clearTimeout(this.timer)
    this.request?.abort()
  }
}
