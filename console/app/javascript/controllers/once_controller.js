import { Controller } from "@hotwired/stimulus"

// A password that is shown once (MADE-PASSWORD). Its page answered a post: the address becomes the change's own, so a reload
// opens that and posts nothing. Escape or a click outside doesn't lose it. As the page goes, the password goes from it first,
// so the browser's Back can't bring it out of its memory.
export default class extends Controller {
  static targets = ["secret"]
  static values = { path: String }

  connect() {
    window.history.replaceState(window.history.state, "", this.pathValue)
    this.element.close()
    this.element.showModal()
    this.gone = () => this.clear()
    window.addEventListener("pagehide", this.gone)
  }

  disconnect() {
    window.removeEventListener("pagehide", this.gone)
    this.clear()
  }

  stay(event) {
    event.preventDefault()
  }

  // A browser may close it by itself, such as at a second Escape.
  reopen() {
    if (this.element.isConnected && !this.element.open && this.hasSecretTarget) this.element.showModal()
  }

  done() {
    this.clear()
  }

  clear() {
    if (this.hasSecretTarget) this.secretTarget.remove()
  }
}
