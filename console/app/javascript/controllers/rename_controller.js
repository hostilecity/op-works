import { Controller } from "@hotwired/stimulus"

// Rename's dialog (INSTANCE-RENAME, mockup settings-rename-dialogs.html): the DNS name follows the name, with -vm after it if
// it has that now, until it is edited; what the rename does shows once something changes, and Rename stays off until then. The server renders the
// same lines for the values it has, and checks both fields.
export default class extends Controller {
  static targets = ["name", "label", "edited", "changed", "dns", "button"]
  static values = { name: String, label: String, suffix: String }

  connect() {
    this.read()
    // A live refresh of a dialog nobody changed turns the button on, as the server's page has it.
    this.refreshed = () => this.read()
    document.addEventListener("turbo:morph", this.refreshed)
  }

  read() {
    this.own = this.editedTarget.value === "1" || this.typed(this.labelTarget) !== this.suggested()
    this.mark()
    this.show()
  }

  disconnect() {
    document.removeEventListener("turbo:morph", this.refreshed)
  }

  follow() {
    if (!this.own) this.labelTarget.value = this.suggested()
    this.show()
  }

  edited() {
    this.own = true
    this.mark()
    this.show()
  }

  // Tells the server that the DNS name is the one typed, though it may be today's.
  mark() {
    this.editedTarget.value = this.own ? "1" : ""
  }

  show() {
    const label = this.typed(this.labelTarget) || `${this.typed(this.nameTarget)}${this.suffixValue}`
    const dns = label !== this.labelValue
    const changed = dns || this.typed(this.nameTarget) !== this.nameValue
    this.changedTargets.forEach((line) => { line.hidden = !changed })
    this.dnsTargets.forEach((line) => { line.hidden = !dns })
    this.buttonTarget.disabled = !changed || this.typed(this.nameTarget) === ""
  }

  // The DNS name it has while its name is its own, else the name and its suffix.
  suggested() {
    const name = this.typed(this.nameTarget)
    return name === this.nameValue ? this.labelValue : `${name}${this.suffixValue}`
  }

  typed(field) {
    return field.value.trim().toLowerCase()
  }
}
