import { Controller } from "@hotwired/stimulus"

// Submits the surrounding form when a field changes (the project picker, FR-S.7).
export default class extends Controller {
  submit() {
    this.element.requestSubmit()
  }
}
