import { Controller } from "@hotwired/stimulus"

// A tenant's rule drawers (ACCESS-PORTS): the internet as a source shows each target's WAN port; "What changes" follows
// the source and the targets ticked; in Edit, unticking every target turns Save into Remove rule (owner, 2026-12-16);
// in Add outbound rule, the destination type shows its list, and a port preset fills the ports. The server checks
// everything again when it's submitted.
export default class extends Controller {
  static targets = ["source", "target", "wan", "internetTip", "targetsHint", "sourceName", "targetNames", "submit", "group", "portStep", "ports", "protocol"]
  static values = { removeLabel: String }

  connect() {
    this.source()
  }

  source() {
    const picked = this.sourceTargets.find((input) => input.checked)
    const internet = picked?.dataset.internet === "true"
    if (this.sourceTargets.length) {
      this.wanTargets.forEach((field) => { field.hidden = !internet })
      if (this.hasInternetTipTarget) this.internetTipTarget.hidden = !internet
      if (this.hasTargetsHintTarget) this.targetsHintTarget.textContent = internet ? "(one or more, each with a WAN port)" : "(one or more)"
    }
    if (this.hasSourceNameTarget && picked) this.sourceNameTarget.textContent = picked.dataset.label
    this.update()
  }

  update() {
    const ticked = this.targetTargets.filter((input) => input.checked)
    this.wanTargets.forEach((field) => {
      const box = field.closest("label")?.querySelector("input[type=checkbox]")
      field.querySelector("input").disabled = box ? !box.checked : false
    })
    if (this.hasTargetNamesTarget && this.targetTargets.length) {
      this.targetNamesTarget.textContent = ticked.length ? ticked.map((input) => input.dataset.label).join(", ") : (this.removeLabelValue ? "nothing: the rule is removed" : "the ports you tick")
    }
    if (this.hasSubmitTarget && this.removeLabelValue) {
      this.submitTarget.textContent = ticked.length ? this.submitTarget.dataset.label : this.removeLabelValue
      this.submitTarget.classList.toggle("btn-danger", !ticked.length)
      this.submitTarget.classList.toggle("btn", !!ticked.length)
    }
  }

  kind(event) {
    const kind = event.target.value
    this.groupTargets.forEach((group) => { group.hidden = group.dataset.kind !== kind })
    if (this.hasPortStepTarget) this.portStepTarget.hidden = kind === "port"
    this.element.querySelectorAll("input[name='tenant_access_request[destination]']:checked").forEach((input) => {
      if (!input.value.startsWith(kind)) input.checked = false
    })
  }

  preset(event) {
    const { port, protocol } = event.target.dataset
    if (this.hasPortsTarget) this.portsTarget.value = port || ""
    if (this.hasProtocolTarget && protocol) this.protocolTarget.value = protocol
    if (!port && this.hasPortsTarget) this.portsTarget.focus()
  }
}
