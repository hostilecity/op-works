import { Controller } from "@hotwired/stimulus"

// Add route (TUNNEL-ROUTE-TAKEOVER): says that the hostname typed is on another tunnel, as Cloudflare had it when it was last
// tested. The change's page says it again from Cloudflare itself, before anyone approves it.
export default class extends Controller {
  static targets = ["label", "zone", "words"]
  static values = { elsewhere: Object }

  connect() {
    this.show()
  }

  show() {
    const label = this.labelTarget.value.trim().toLowerCase().replace(/\.$/, "")
    this.wordsTarget.hidden = !Object.hasOwn(this.elsewhereValue, `${label}.${this.zoneTarget.value}`)
  }
}
