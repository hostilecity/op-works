import { Controller } from "@hotwired/stimulus"

// Create tenant (mockup tenant-new.html): "What this creates" follows the chosen posture and the name typed. The server
// renders every posture's next free VLAN and /28; this shows the chosen one's, names the tenant's port group, interface
// and root folder, and shows the note for a legacy tenant of the name typed. Without script, the posture and name the
// page opened with stay shown, and the server checks the choice again.
export default class extends Controller {
  static targets = ["posture", "preview", "nameInput", "name", "root", "legacy"]

  connect() {
    this.refused = this.hasNameInputTarget && this.nameInputTarget.getAttribute("aria-invalid") === "true" ? this.typed() : null
    this.update()
  }

  update() {
    const chosen = this.postureTargets.find((input) => input.checked)?.value
    this.previewTargets.forEach((preview) => { preview.hidden = preview.dataset.posture !== chosen })
    // A name that can't be one is not shown in what it would create.
    const typed = this.hasNameInputTarget ? this.typed() : ""
    const name = typed !== this.refused && this.nameInputTarget.validity.valid ? typed : ""
    this.nameTargets.forEach((target) => { target.textContent = `t_${name === "" ? "<name>" : name.replaceAll("-", "_")}` })
    this.rootTargets.forEach((target) => { target.textContent = name === "" ? "<name>" : name })
    this.legacyTargets.forEach((note) => { note.hidden = note.dataset.name !== name })
  }

  typed() {
    return this.nameInputTarget.value.trim()
  }
}
