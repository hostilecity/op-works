import { Controller } from "@hotwired/stimulus"

// A schedule's time (LOCAL-TIME): the line under it says the time typed, and nothing for UTC, which has no clock change.
export default class extends Controller {
  static targets = ["at", "zone", "clocks"]
  static values = { zone: String }

  show() {
    if (!this.hasClocksTarget) return
    const at = this.atTarget.value.trim()
    this.clocksTarget.hidden = (this.hasZoneTarget ? this.zoneTarget.value : this.zoneValue) === "UTC" || !/^([01]\d|2[0-3]):[0-5]\d$/.test(at)
    this.clocksTarget.textContent = `Stays at ${at} when the clocks change`
  }
}
