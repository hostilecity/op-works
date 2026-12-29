import { Controller } from "@hotwired/stimulus"

// Create tenant (mockups rails-create*.html): "What this creates" follows what is chosen to run in it. The server renders
// every choice with its next free networks; this shows the one made, says so when there is none, and shows the note for a
// legacy tenant of the name typed. Without script, what the page opened with stays shown, and the server checks it again.
export default class extends Controller {
  static targets = ["posture", "preview", "nameInput", "legacy", "chosen", "none"]

  connect() {
    this.refused = this.hasNameInputTarget && this.nameInputTarget.getAttribute("aria-invalid") === "true" ? this.typed() : null
    this.update()
  }

  update() {
    const chosen = this.postureTargets.filter((input) => input.checked).map((input) => input.value).join(" ")
    this.previewTargets.forEach((preview) => { preview.hidden = preview.dataset.postures !== chosen })
    this.chosenTargets.forEach((part) => { part.hidden = chosen === "" })
    this.noneTargets.forEach((part) => { part.hidden = chosen !== "" })
    const typed = this.hasNameInputTarget ? this.typed() : ""
    const name = typed !== this.refused && this.nameInputTarget.validity.valid ? typed : ""
    this.legacyTargets.forEach((note) => { note.hidden = note.dataset.name !== name })
  }

  typed() {
    return this.nameInputTarget.value.trim()
  }
}
