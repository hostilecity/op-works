import { Controller } from "@hotwired/stimulus"

// Keeps a destructive action's button off until the resource's name is typed exactly (FR-S.3). A live refresh would turn it
// on, as the server's page has it, so it is looked at again after each.
export default class extends Controller {
  static targets = ["input", "button"]
  static values = { expected: String }

  connect() {
    this.check()
    this.refreshed = () => this.check()
    document.addEventListener("turbo:morph", this.refreshed)
  }

  disconnect() {
    document.removeEventListener("turbo:morph", this.refreshed)
  }

  check() {
    this.buttonTarget.disabled = this.inputTarget.value.trim() !== this.expectedValue
  }
}
