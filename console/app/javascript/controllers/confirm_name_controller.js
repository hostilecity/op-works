import { Controller } from "@hotwired/stimulus"

// Keeps a destructive action's button off until the resource's name is typed exactly (FR-S.3).
export default class extends Controller {
  static targets = ["input", "button"]
  static values = { expected: String }

  connect() {
    this.check()
  }

  check() {
    this.buttonTarget.disabled = this.inputTarget.value.trim() !== this.expectedValue
  }
}
