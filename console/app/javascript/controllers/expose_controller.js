import { Controller } from "@hotwired/stimulus"

// Expose port (ACCESS-PORTS): a preset fills the name, ports and protocol; Custom clears them for the owner's own. The
// server checks everything again when it's submitted.
export default class extends Controller {
  static targets = ["name", "ports", "protocol"]

  preset(event) {
    const { port, protocol, name } = event.target.dataset
    this.nameTarget.value = name || ""
    this.portsTarget.value = port || ""
    if (protocol) this.protocolTarget.value = protocol
    this.nameTarget.focus()
  }
}
