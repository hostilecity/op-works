import { Controller } from "@hotwired/stimulus"

// Expose port (ACCESS-PORTS): Name, Ports and Protocol are Custom's alone, and show with it (by style, custom-only). They are
// cleared each time a choice is made, and asked for only while they show. The server checks everything again.
export default class extends Controller {
  static targets = ["custom", "field", "protocol"]

  connect() {
    this.ask()
  }

  chosen() {
    this.fieldTargets.forEach((field) => {
      field.value = ""
      field.dispatchEvent(new Event("input", { bubbles: true })) // what was said of it goes too
    })
    this.protocolTarget.selectedIndex = 0
    this.ask()
    if (this.customTarget.checked) this.fieldTargets[0].focus()
  }

  ask() {
    const custom = this.customTarget.checked
    this.fieldTargets.forEach((field) => {
      field.required = custom
      if (custom && field.dataset.pattern) field.pattern = field.dataset.pattern
      else field.removeAttribute("pattern")
    })
  }
}
