import { Controller } from "@hotwired/stimulus"

// Restore's dialog: its time is asked for only while "A point in time" is chosen. The server checks it too.
export default class extends Controller {
  static targets = ["choice", "field"]

  connect() {
    this.toggle()
  }

  toggle() {
    this.fieldTarget.required = this.choiceTarget.checked
  }
}
