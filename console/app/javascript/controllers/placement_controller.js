import { Controller } from "@hotwired/stimulus"

// A placeable path's disk (VOLUME-ROLES): the path under the select follows the disk chosen. The server works out each
// path; this only shows the one for the option picked.
export default class extends Controller {
  static targets = ["select", "path"]
  static values = { paths: Object }

  show() {
    this.pathTarget.textContent = this.pathsValue[this.selectTarget.value] ?? this.pathsValue[""]
  }
}
