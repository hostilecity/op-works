import { Controller } from "@hotwired/stimulus"

// Create tenant (mockup tenant-new.html): "What this creates" follows the chosen posture and project. The server renders
// every posture's next free VLAN and /28; this shows the chosen one's and names the project's port group and interface.
// Without script, the posture the page opened with stays shown, and the server checks the choice again.
export default class extends Controller {
  static targets = ["posture", "preview", "project", "name"]

  connect() {
    this.update()
  }

  update() {
    const chosen = this.postureTargets.find((input) => input.checked)?.value
    this.previewTargets.forEach((preview) => { preview.hidden = preview.dataset.posture !== chosen })
    const project = this.hasProjectTarget ? this.projectTarget.value : ""
    this.nameTargets.forEach((name) => { name.textContent = `t_${project.replaceAll("-", "_")}` })
  }
}
