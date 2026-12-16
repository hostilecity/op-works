import { Controller } from "@hotwired/stimulus"

// An add-rule drawer's form (ACCESS-V3): a port preset fills the name, ports and protocol; a port the VM exposes already
// is named as it is; the fields a source needs show with it; and "What changes" follows the form. The server checks
// everything again when it's submitted.
export default class extends Controller {
  static targets = ["name", "ports", "protocol", "source", "destination", "exposeLine", "exposeName", "exposePorts", "allowPorts", "sourceName", "destName",
                    "internetFields", "networkFields", "confirmField", "group", "portStep", "file", "changeLabel", "submit"]
  static values = { vm: String, exposures: Object, source: String }

  connect() {
    this.file = this.hasFileTarget ? this.fileTarget.textContent : ""
    this.changeLabel = this.hasChangeLabelTarget ? this.changeLabelTarget.textContent : ""
    this.submitLabel = this.hasSubmitTarget ? this.submitTarget.textContent : ""
    this.update()
  }

  preset(event) {
    const { port, protocol, name } = event.target.dataset
    if (this.hasPortsTarget) this.portsTarget.value = port || ""
    if (this.hasProtocolTarget && protocol) this.protocolTarget.value = protocol
    if (this.hasNameTarget) this.nameTarget.value = this.exposed(port || "", protocol || "TCP") || name || ""
    ;(port ? this.element.querySelector("[data-access-rule-target=source]:checked, [data-access-rule-target=destination]:checked") : this.portsTarget)?.focus?.()
    this.update()
  }

  kind(event) {
    const kind = event.target.value
    this.groupTargets.forEach((group) => {
      group.hidden = group.dataset.kind !== kind
    })
    if (this.hasPortStepTarget) this.portStepTarget.hidden = kind === "port"
    this.destinationTargets.filter((input) => input.checked && !input.value.startsWith(kind)).forEach((input) => { input.checked = false })
    this.update()
  }

  // The name of the exposure with these ports and protocol, if the VM has one.
  exposed(ports, protocol) {
    const list = ports.split(/[\s,]+/).filter(Boolean).map((p) => p.replace("-", ":"))
    const found = Object.entries(this.exposuresValue || {}).find(([, spec]) => spec.protocol === protocol && JSON.stringify(spec.ports) === JSON.stringify(list))
    return found && found[0]
  }

  update() {
    const ports = this.hasPortsTarget ? this.portsTarget.value.trim() : ""
    const protocol = this.hasProtocolTarget ? this.protocolTarget.value.toLowerCase() : "tcp"
    const label = ports ? `${ports}/${protocol}` : "the ports you choose"
    const source = this.sourceTargets.find((input) => input.checked)
    const destination = this.destinationTargets.find((input) => input.checked)

    if (this.hasExposeLineTarget) {
      const held = this.exposed(ports, this.hasProtocolTarget ? this.protocolTarget.value : "TCP")
      if (held && this.hasNameTarget) this.nameTarget.value = held
      this.exposeLineTarget.hidden = Boolean(held)
      this.exposeNameTarget.textContent = this.hasNameTarget ? this.nameTarget.value : ""
      this.exposePortsTarget.textContent = label
    }
    if (this.hasSourceNameTarget && source) this.sourceNameTarget.textContent = source.dataset.label
    if (this.hasInternetFieldsTarget) this.internetFieldsTarget.hidden = !(source && source.dataset.internet)
    if (this.hasNetworkFieldsTarget) this.networkFieldsTarget.hidden = !(source && source.dataset.unknownNetwork === "true")
    const chosen = source || destination
    if (this.hasConfirmFieldTarget) this.confirmFieldTarget.hidden = !(chosen && chosen.dataset.sameNetwork === "true")

    let allow = label
    if (destination && this.hasDestNameTarget) {
      this.destNameTarget.textContent = destination.dataset.label
      if (destination.value.startsWith("port:")) allow = destination.dataset.ports
    }
    // A VM's exposed port is a rule in that VM's file: its own change, new or open.
    const other = destination && destination.dataset.file
    if (this.hasFileTarget) this.fileTarget.textContent = other || this.file
    if (this.hasChangeLabelTarget) this.changeLabelTarget.textContent = other ? destination.dataset.changeLabel : this.changeLabel
    if (this.hasSubmitTarget) this.submitTarget.textContent = other ? destination.dataset.submitLabel : this.submitLabel
    if (this.hasAllowPortsTarget) this.allowPortsTarget.textContent = allow
  }
}
