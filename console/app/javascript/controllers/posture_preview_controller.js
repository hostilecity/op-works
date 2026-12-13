import { Controller } from "@hotwired/stimulus"

// Create tenant (mockup tenant-new.html): "What this creates" follows the chosen posture and the name typed. The server
// renders every posture's next free VLAN and /28; this shows the chosen one's and names the tenant's port group and
// interface. Without script, the posture the page opened with stays shown, and the server checks the choice again.
export default class extends Controller {
  static targets = ["posture", "preview", "nameInput", "name"]

  connect() {
    this.update()
  }

  update() {
    const chosen = this.postureTargets.find((input) => input.checked)?.value
    this.previewTargets.forEach((preview) => { preview.hidden = preview.dataset.posture !== chosen })
    const name = this.hasNameInputTarget ? this.nameInputTarget.value.trim() : ""
    this.nameTargets.forEach((target) => { target.textContent = `t_${name === "" ? "<name>" : name.replaceAll("-", "_")}` })
  }
}
