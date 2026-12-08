// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import "@hotwired/turbo-rails"
import "controllers"

// Forms that are typed into submit outside Turbo (data-turbo="false"): after a deploy changes a tracked asset, Turbo
// reloads the page instead of showing the answer, so what to fix, or that it saved, is lost. Turbo also stops a second
// submit while the first is on its way, so this does it for them: a double click on Approve would otherwise show the
// second request's "code already used" for a change the first one approved.
// The block ends after a few seconds, so a submit stopped with Esc can be sent again (review R154-2).
const DOUBLE_SUBMIT_MS = 5000
let submitted = new WeakMap()
document.addEventListener("submit", (event) => {
  const form = event.target
  if (form.dataset.turbo !== "false" || event.defaultPrevented) return
  if (event.timeStamp - (submitted.get(form) ?? -Infinity) < DOUBLE_SUBMIT_MS) event.preventDefault()
  else submitted.set(form, event.timeStamp)
})
window.addEventListener("pageshow", () => { submitted = new WeakMap() }) // back to this page, from the browser's cache
