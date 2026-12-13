import { Controller } from "@hotwired/stimulus"

// Request a VM (VM-DNS-ZONE, mockup tenant-request.html): "DNS name" follows the name and the zone as they're typed and
// chosen, as <name>-vm.<zone>. The server renders the same text from the form's values, so without script it's right
// after Check.
export default class extends Controller {
  static targets = ["name", "zone", "preview"]

  connect() {
    this.update()
  }

  update() {
    if (!this.hasPreviewTarget) return
    const name = this.hasNameTarget ? this.nameTarget.value.trim().toLowerCase() : ""
    const zone = this.hasZoneTarget ? this.zoneTarget.value : ""
    this.previewTarget.textContent = `${name || "<name>"}-vm.${zone || "<zone>"}`
  }
}
