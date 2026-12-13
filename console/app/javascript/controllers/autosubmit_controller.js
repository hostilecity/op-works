import { Controller } from "@hotwired/stimulus"

// Submits the surrounding form when a field changes: a list's own filters, such as its Project select (PROJECT-PAGES).
export default class extends Controller {
  submit() {
    this.element.requestSubmit()
  }
}
