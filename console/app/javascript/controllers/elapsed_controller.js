import { Controller } from "@hotwired/stimulus"

// How long a running step has taken (CHANGE-STEPS), counted on from what the server said, so the reader's clock doesn't
// matter. A live refresh brings a new count.
export default class extends Controller {
  static values = { seconds: Number }

  connect() {
    this.timer = setInterval(() => this.show(), 1000)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  secondsValueChanged() {
    this.since = performance.now()
    this.show()
  }

  show() {
    const seconds = this.secondsValue + Math.floor((performance.now() - this.since) / 1000)
    this.element.textContent = seconds < 60 ? `${seconds}s` : `${Math.floor(seconds / 60)}m ${seconds % 60}s`
  }
}
