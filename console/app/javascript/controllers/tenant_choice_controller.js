import { Controller } from "@hotwired/stimulus"

// Request a VM (ACCESS-SEGMENTS, TENANT-RENAME): Open pull request stays off while no tenant that can take a VM is
// chosen. The server refuses such a tenant again, so without script only that check applies. A tenant fixed by the page
// that opened the form has no select: nothing to check. Nor is there with no DNS zone to offer (VM-DNS-ZONE): the
// button then stays off whatever the tenant.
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
