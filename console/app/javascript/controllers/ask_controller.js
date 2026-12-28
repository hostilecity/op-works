import { Controller } from "@hotwired/stimulus"
import { Turbo } from "@hotwired/turbo-rails"

// Asks before a form with data-turbo-confirm is sent, in the console's own dialog. Its words are the form's (the ask
// helper). Closing it any way but its button sends nothing. Without script the form is sent at once, as with Turbo's.
export default class extends Controller {
  static targets = ["question", "body", "says", "approval", "keep", "button"]

  connect() {
    Turbo.config.forms.confirm = (message, form, submitter) => this.ask(message, form, submitter)
  }

  ask(message, form, submitter) {
    this.answer?.(false)
    const { askQuestion, askSays, askButton, askKeep, askDanger, askApproval } = form.dataset
    this.questionTarget.textContent = askQuestion || message
    this.saysTarget.textContent = askSays || ""
    this.bodyTarget.hidden = !askSays
    this.approvalTarget.hidden = !askApproval
    this.keepTarget.textContent = askKeep || "Cancel"
    this.buttonTarget.textContent = askButton || submitter?.textContent.trim() || "Yes"
    this.buttonTarget.className = askDanger ? "btn-danger" : "btn"
    this.element.showModal()
    return new Promise((resolve) => { this.answer = resolve })
  }

  yes() {
    this.done(true)
    this.element.close()
  }

  no() {
    this.element.close()
  }

  // Escape, Close and Cancel.
  closed() {
    this.done(false)
  }

  backdrop(event) {
    if (event.target === this.element) this.no()
  }

  // Back, in the browser, while it asks: its form is gone.
  left({ detail }) {
    if (detail.action === "restore" && this.element.open) this.no()
  }

  done(answer) {
    this.answer?.(answer)
    this.answer = null
  }
}
