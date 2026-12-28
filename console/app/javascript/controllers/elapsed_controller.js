import { Controller } from "@hotwired/stimulus"

// How long a running step has taken (CHANGE-STEPS), counted on from what the server said, so the reader's clock doesn't
// matter. A live refresh brings a new count. words: as a sentence has it, in minutes (UnderWayHelper#elapsed_words).
export default class extends Controller {
  static values = { seconds: Number, words: Boolean }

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
    const text = this.wordsValue ? this.words(seconds) : this.exact(seconds)
    if (this.element.textContent !== text) this.element.textContent = text
  }

  // As the server says it (LocalTimeHelper#duration_words).
  exact(seconds) {
    const rest = seconds % 60
    return seconds >= 60 && seconds < 600 && rest ? `${Math.floor(seconds / 60)} min ${rest} s` : this.words(seconds)
  }

  words(seconds) {
    if (seconds < 60) return `${seconds} s`
    const minutes = Math.floor(seconds / 60)
    const hours = Math.floor(minutes / 60)
    return [hours && `${hours} h`, (minutes % 60 || !hours) && `${minutes % 60} min`].filter(Boolean).join(" ")
  }
}
