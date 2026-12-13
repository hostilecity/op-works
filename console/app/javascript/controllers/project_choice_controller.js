import { Controller } from "@hotwired/stimulus"

// Request a VM (ACCESS-SEGMENTS): Open pull request stays off while no project that can take a VM is chosen. The
// server refuses such a project again, so without script only that check applies. A project fixed by the page that
// opened the form (PROJECT-PAGES) has no select: nothing to check.
export default class extends Controller {
  static targets = ["select", "submit"]

  connect() {
    this.check()
  }

  check() {
    if (!this.hasSelectTarget) return
    const option = this.selectTarget.selectedOptions[0]
    this.submitTarget.disabled = !option || option.value === "" || option.disabled
  }
}
