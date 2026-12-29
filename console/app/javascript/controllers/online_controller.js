import { Controller } from "@hotwired/stimulus"

// Put an app online (ONLINE-ONE-CHANGE): what has to be allowed depends on the tunnel, the port and the hostname, so when one of them
// changes the server is asked for that part of the form again, which reach_controller.js then keeps as it was ticked. Nothing else
// of the form is sent for it. The server checks everything once more when the form is sent.
export default class extends Controller {
  static targets = ["named"]
  static values = { url: String }

  // Whose certificate the app must have: the hostname as it is typed.
  name() {
    const [label, zone] = ["hostname", "zone"].map((field) => this.element.querySelector(`[name="online[${field}]"]`)?.value.trim().toLowerCase())
    this.namedTarget.textContent = label ? `${label}.${zone}` : "this hostname"
  }

  changed(event) {
    if (!("onlineAsks" in event.target.dataset)) return
    const url = new URL(this.urlValue, window.location.href)
    this.element.querySelectorAll("[data-online-asks]").forEach((field) => url.searchParams.set(field.name, field.value))
    const frame = this.element.querySelector("#reach_frame")
    if (frame) frame.src = url.href
  }
}
