import { Controller } from "@hotwired/stimulus"

// A disclosure in the top bar (the bell, the account menu; TOPBAR-BELL) stays as the owner left it when a live refresh
// morphs the page: the server's markup never has open, so the morph would otherwise close a panel being read. The list
// inside still updates.
export default class extends Controller {
  keep(event) {
    if (event.target === this.element && event.detail.attributeName === "open") event.preventDefault()
  }
}
