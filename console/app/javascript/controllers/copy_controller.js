import { Controller } from "@hotwired/stimulus"

// Copies what is beside its button. The button is hidden without script, and where the browser has no clipboard for the page.
export default class extends Controller {
  static targets = ["text", "button", "said"]

  connect() {
    if (navigator.clipboard) this.buttonTarget.hidden = false
  }

  async copy() {
    try {
      await navigator.clipboard.writeText(this.textTarget.textContent.trim())
      this.said("Copied")
    } catch {
      this.said("Couldn't copy it")
    }
  }

  said(words) {
    this.saidTarget.textContent = words
    this.buttonTarget.title = words
    this.buttonTarget.classList.toggle("done", words === "Copied")
    clearTimeout(this.timer)
    this.timer = setTimeout(() => { this.saidTarget.textContent = ""; this.buttonTarget.removeAttribute("title"); this.buttonTarget.classList.remove("done") }, 2000)
  }

  disconnect() {
    clearTimeout(this.timer)
  }
}
