// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import "@hotwired/turbo-rails"
import "controllers"

// Forms that are typed into submit outside Turbo (data-turbo="false"): after a deploy changes a tracked asset, Turbo
// reloads the page instead of showing the answer, so what to fix, or that it saved, is lost. Turbo also stops a second
// submit while the first is on its way, so this does it for them: a double click on Approve would otherwise show the
// second request's "code already used" for a change the first one approved.
const submitted = new Set()
document.addEventListener("submit", (event) => {
  const form = event.target
  if (form.dataset.turbo !== "false" || event.defaultPrevented) return
  if (submitted.has(form)) event.preventDefault()
  else submitted.add(form)
})
window.addEventListener("pageshow", () => submitted.clear()) // back to this page, from the browser's cache
