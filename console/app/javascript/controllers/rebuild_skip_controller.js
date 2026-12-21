import { Controller } from "@hotwired/stimulus"

// The Rebuild card's Skip the backup (VOLUME-REBUILD): ticked, it shows the second factor box (a fieldset disabled
// while hidden, so its required code doesn't block Back up and rebuild) and names the button for what it does.
export default class extends Controller {
  static targets = ["box", "code"]

  connect() {
    this.label = this.button?.textContent
    this.toggle()
  }

  get button() {
    return this.element.querySelector("button[type=submit]")
  }

  toggle() {
    const skip = this.boxTarget.checked
    this.codeTarget.hidden = !skip
    this.codeTarget.disabled = !skip
    if (this.button) this.button.textContent = skip ? "Rebuild without a backup" : this.label
  }
}
