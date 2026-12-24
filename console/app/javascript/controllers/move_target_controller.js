import { Controller } from "@hotwired/stimulus"

// The Move dialog's button names the disk chosen (MOUNT-MOVE). Without script it says Move, and what is chosen is sent.
export default class extends Controller {
  static targets = [ "choice", "button" ]

  connect() {
    this.show()
  }

  show() {
    const chosen = this.choiceTargets.find((choice) => choice.checked)
    if (chosen) this.buttonTarget.textContent = chosen.dataset.label
  }
}
