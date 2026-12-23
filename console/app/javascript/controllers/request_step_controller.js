import { Controller } from "@hotwired/stimulus"

// Request instance's steps (REQUEST-STEPS). Every button works without this script; it adds:
// - Add volume, Attach, Remove and a tenant's Change put their answer in place of the form, so each isn't one more page
//   for the browser's Back;
// - Services' button says Skip while nothing is ticked, and an empty System disk shows the picked size's;
// - a page the browser brings back whole from its memory is read again: another page may have saved since.
export default class extends Controller {
  static targets = ["disk", "forward"]

  connect() {
    this.restored = (event) => { if (event.persisted) location.reload() }
    window.addEventListener("pageshow", this.restored)
    this.name()
  }

  disconnect() {
    window.removeEventListener("pageshow", this.restored)
  }

  name() {
    if (this.hasDiskTarget) this.diskTarget.placeholder = this.element.querySelector("[data-disk]:checked")?.dataset.disk || ""
    if (this.hasForwardTarget) this.forwardTarget.textContent = this.element.querySelector(".pk-top input:checked") ? "Continue" : "Skip"
  }

  async send(event) {
    const button = event.submitter
    if (!button?.hasAttribute("data-in-place")) return
    event.preventDefault()
    if (this.sending) return
    this.sending = true
    try {
      const response = await fetch(this.element.action, { method: "POST", body: new FormData(this.element, button), headers: { Accept: "text/html" } })
      const page = new DOMParser().parseFromString(await response.text(), "text/html")
      const next = page.getElementById(this.element.id)
      if (!next) return location.assign(this.element.action) // signed out, or gone: the page says so
      const known = new Set([...this.element.querySelectorAll("[id]")].map((element) => element.id))
      this.element.replaceWith(next)
      const added = [...next.querySelectorAll("input[id]:not([type=hidden])")].find((field) => !known.has(field.id))
      ;(added || next.querySelector(`[name="${button.name}"]`) || next.querySelector("#continue"))?.focus()
    } catch {
      location.assign(this.element.action) // no answer: what was saved is on the page
    } finally {
      this.sending = false
    }
  }
}
