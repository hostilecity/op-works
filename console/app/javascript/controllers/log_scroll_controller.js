import { Controller } from "@hotwired/stimulus"

// A live log's Auto-scroll (owner, 2026-12-22): ticked, the log's own box stays at its newest line as lines arrive; the
// page itself never scrolls. Scrolling up in the box unticks it, and scrolling back to the end ticks it again. The
// choice outlives a live refresh's morph and nothing else: each page load starts ticked.
export default class extends Controller {
  static targets = [ "box", "toggle", "label" ]
  // at: the id of the line to open at, when it opens at one: then nothing follows the end until the reader goes there.
  static values = { live: { type: Boolean, default: true }, at: String }

  connect() {
    const at = this.atValue && document.getElementById(this.atValue)
    this.following = !at
    this.show()
    if (at) this.toLine(at)
    else this.toEnd()
    this.lines = new MutationObserver(() => this.follow())
    this.lines.observe(this.boxTarget, { childList: true })
    this.size = new ResizeObserver(() => this.follow()) // lines wrap anew in a narrower box
    this.size.observe(this.boxTarget)
  }

  disconnect() {
    this.lines.disconnect()
    this.size.disconnect()
    cancelAnimationFrame(this.frame)
    this.frame = null
  }

  // The tick is shown only here, as without JavaScript there is nothing to tick, and goes once no more lines come. A
  // reader on it then is on the log.
  liveValueChanged() {
    if (!this.liveValue && document.activeElement === this.toggleTarget) this.boxTarget.focus({ preventScroll: true })
    this.labelTarget.hidden = !this.liveValue
  }

  toggled() {
    this.following = this.toggleTarget.checked
    this.follow()
  }

  // Any move up stops it, however small, so a slow drag on a phone isn't pulled back. A box that got shorter moves its
  // end up by itself, which isn't the reader. Near enough to the end, going down, follows again.
  scrolled() {
    const { scrollTop, scrollHeight, clientHeight } = this.boxTarget
    const end = scrollHeight - clientHeight
    const top = Math.min(scrollTop, end) // iOS bounces past the end
    const up = top <= this.top - 1 && end >= this.end
    const down = top > this.top
    this.top = top
    this.end = end
    if (up) this.following = false
    else if (down && end - top <= 4) this.following = true
    this.show()
  }

  // A morph would put back the server's markup: hidden, and ticked.
  keep(event) {
    const { target, detail } = event
    if (target === this.labelTarget && detail.attributeName === "hidden") event.preventDefault()
    if (target === this.toggleTarget && detail.attributeName === "checked") event.preventDefault()
  }

  // Once a frame, however many batches of lines came in it.
  follow() {
    if (!this.following || this.frame) return
    this.frame = requestAnimationFrame(() => {
      this.frame = null
      if (this.following) this.toEnd()
    })
  }

  toEnd() {
    this.boxTarget.scrollTop = this.boxTarget.scrollHeight
    this.top = this.boxTarget.scrollTop
    this.end = this.boxTarget.scrollHeight - this.boxTarget.clientHeight
  }

  // In the middle of the box. The page's own scroll is the browser's, by the address.
  toLine(line) {
    this.boxTarget.scrollTop = line.offsetTop - this.boxTarget.offsetTop - (this.boxTarget.clientHeight - line.offsetHeight) / 2
    this.top = this.boxTarget.scrollTop
    this.end = this.boxTarget.scrollHeight - this.boxTarget.clientHeight
  }

  show() {
    if (this.toggleTarget.checked !== this.following) this.toggleTarget.checked = this.following
  }
}
