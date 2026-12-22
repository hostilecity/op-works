import { Controller } from "@hotwired/stimulus"

// A <details> a live refresh leaves as the reader left it (CHANGE-PAGE's Technical details): the morph would otherwise
// close or open it to match the server's markup while it is being read.
export default class extends Controller {
  keep(event) {
    if (event.target === this.element && event.detail.attributeName === "open") event.preventDefault()
  }
}
