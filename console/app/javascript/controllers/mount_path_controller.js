import { Controller } from "@hotwired/stimulus"

// Where a volume will be mounted, on the Disks tab's Add and Attach (INSTANCE-DISKS-TAB): /srv/<name>, following the name
// typed or the volume chosen. The server renders the same from the form's values, so without script it's right once sent.
export default class extends Controller {
  static targets = [ "from", "path" ]

  connect() {
    this.show()
  }

  show() {
    const from = this.fromTarget
    const name = from.selectedOptions ? from.selectedOptions[0]?.dataset.name : from.value.trim()
    this.pathTarget.textContent = `/srv/${name || "<name>"}`
  }
}
