import { Controller } from "@hotwired/stimulus"

// Prints the recovery codes page (no inline handlers: the CSP forbids them).
export default class extends Controller {
  print() {
    window.print()
  }
}
