import { Controller } from "@hotwired/stimulus"

// A container's logs (SERVICE-TABS-DOCKER): the dialog asks for them as it opens, once, through the form that the code
// dialog takes (second_factor_controller), and again when another number of lines is chosen. The newest line shows first.
export default class extends Controller {
  static targets = ["button", "lines"]
  static values = { asked: Boolean }

  connect() {
    if (this.hasLinesTarget) this.linesTarget.scrollTop = this.linesTarget.scrollHeight
    if (!this.askedValue) this.timer = setTimeout(() => this.ask(), 0) // once the dialog is open and the code dialog listens
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  ask() {
    this.askedValue = true
    this.element.requestSubmit(this.buttonTarget)
  }
}
