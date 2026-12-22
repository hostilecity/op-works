import { Controller } from "@hotwired/stimulus"

// A live log's Auto-scroll (owner, 2026-12-22): ticked, the log's own box stays at its newest line as lines arrive; the
// page itself never scrolls. Scrolling up in the box unticks it, and scrolling back to the end ticks it again. The
// choice outlives a live refresh's morph and nothing else: each page load starts ticked.
export default class extends Controller {
  static targets = [ "box", "toggle", "label" ]

  connect() {
    this.following = true
    this.labelTarget.hidden = false // only here: without JavaScript there is nothing to tick
    this.show()
    this.top = this.boxTarget.scrollTop
    this.lines = new MutationObserver(() => this.follow())
    this.lines.observe(this.boxTarget, { childList: true })
    this.size = new ResizeObserver(() => this.follow()) // lines wrap anew in a narrower box
    this.size.observe(this.boxTarget)
    this.toEnd()
  }

  disconnect() {
    this.lines.disconnect()
    this.size.disconnect()
    cancelAnimationFrame(this.frame)
    this.frame = null
  }

  toggled() {
    this.following = this.toggleTarget.checked
    this.follow()
  }

  // Only a move up stops it: a line that arrives moves nothing, and leaves the box short of its end for a moment.
  scrolled() {
    const { scrollTop, scrollHeight, clientHeight } = this.boxTarget
    const up = scrollTop < this.top
    const down = scrollTop > this.top
    this.top = scrollTop
    if (scrollHeight - clientHeight - scrollTop <= 4) {
      if (down) this.following = true
    } else if (up) {
      this.following = false
    }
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
  }

  show() {
    if (this.toggleTarget.checked !== this.following) this.toggleTarget.checked = this.following
  }
}
