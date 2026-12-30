import { Controller } from "@hotwired/stimulus"

// The Network tabs' add-rule drawer (ACCESS-V3): drawn open by the server, it becomes a modal dialog here, so focus stays
// inside it and the page behind is inert. Escape, Close, Cancel or a click on the dimmed page closes it: the address
// goes back to the tab's, and focus back to the button that opened it. Without script, Close and Cancel are links.
export default class extends Controller {
  static values = { closeUrl: String, opener: String }

  connect() {
    this.element.close()
    this.element.showModal()
    // Its title and buttons stay over what scrolls: a field reached with Tab stops clear of them, however tall they are.
    this.room = new ResizeObserver(() => this.clear())
    this.element.querySelectorAll(".svc-dh, .svc-df").forEach((part) => this.room.observe(part))
    this.clear()
    // The field a refused form marks, else the first one: of a group of choices, the one chosen.
    const first = this.element.querySelector("[autofocus]") ||
      this.element.querySelector("input:not([type=hidden]):not([disabled]), select, textarea")
    const chosen = first?.type === "radio" && this.element.querySelector(`input[name="${first.name}"]:checked:not([disabled])`)
    ;(chosen || first)?.focus()
    this.backdrop = (event) => { if (event.target === this.element) this.close(event) }
    this.element.addEventListener("click", this.backdrop)
  }

  clear() {
    const [head, foot] = [".svc-dh", ".svc-df"].map((css) => this.element.querySelector(css)?.offsetHeight || 0)
    this.element.style.scrollPaddingBlock = `${head + 8}px ${foot + 8}px`
  }

  disconnect() {
    this.room?.disconnect()
    this.element.removeEventListener("click", this.backdrop)
  }

  cancel(event) {
    this.close(event)
  }

  close(event) {
    event?.preventDefault()
    this.element.close()
    this.element.remove()
    window.history.replaceState(window.history.state, "", this.closeUrlValue)
    // An opener in a row's closed menu can't take focus: the menu's button does.
    const opener = document.getElementById(this.openerValue)
    ;(opener?.closest("details:not([open])")?.querySelector("summary") || opener)?.focus()
  }
}
