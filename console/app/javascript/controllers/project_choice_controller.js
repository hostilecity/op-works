import { Controller } from "@hotwired/stimulus"

// Request a VM (ACCESS-SEGMENTS): Open pull request stays off while no project that can take a VM is chosen. The
// server refuses such a project again, so without script only that check applies. A project fixed by the page that
// opened the form (PROJECT-PAGES) has no select: nothing to check. Nor is there with no DNS zone to offer
// (VM-DNS-ZONE): the button then stays off whatever the project.
export default class extends Controller {
  static targets = ["select", "submit"]

  connect() {
    this.check()
  }

  check() {
    if (!this.hasSelectTarget || !this.hasSubmitTarget) return
    const option = this.selectTarget.selectedOptions[0]
    this.submitTarget.disabled = !option || option.value === "" || option.disabled
  }
}
