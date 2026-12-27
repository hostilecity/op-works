// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import { Turbo } from "@hotwired/turbo-rails"
import "controllers"

// A part of the page that the worker says has changed (LivePart): the page fetches it itself, as only it knows whose it is
// and so which time zone its times are in. The rest of the page, and what is typed in it, stays.
Turbo.StreamActions.reload_part = function () {
  for (const part of this.targetElements) part.src ? part.reload() : (part.src = part.dataset.src)
}
// Signed out meanwhile, the answer is another page: go there, as a refresh would.
document.addEventListener("turbo:frame-missing", (event) => {
  if (!event.target.dataset.src) return
  event.preventDefault()
  event.detail.visit(event.detail.response)
})

// The person's time zone, asked for by a page that doesn't know it yet (LOCAL-TIME): the next request takes it.
document.addEventListener("turbo:load", () => {
  const zone = document.querySelector("meta[name=time-zone][content='']") && Intl.DateTimeFormat().resolvedOptions().timeZone
  if (zone) document.cookie = `time_zone=${encodeURIComponent(zone)}; path=/; max-age=3600; samesite=lax${location.protocol === "https:" ? "; secure" : ""}`
})

// Forms that are typed into submit outside Turbo (data-turbo="false"): after a deploy changes a tracked asset, Turbo
// reloads the page instead of showing the answer, so what to fix, or that it saved, is lost. Turbo also stops a second
// submit while the first is on its way, so this does it for them: a double click on Approve would otherwise show the
// second request's "code already used" for a change the first one approved.
// The block ends after a few seconds, so a submit stopped with Esc can be sent again (review R154-2).
const DOUBLE_SUBMIT_MS = 5000
let submitted = new WeakMap()
document.addEventListener("submit", (event) => {
  const form = event.target
  if (form.dataset.turbo !== "false" || event.defaultPrevented || form.matches("[data-second-factor]")) return // that dialog's script does it itself
  if (event.timeStamp - (submitted.get(form) ?? -Infinity) < DOUBLE_SUBMIT_MS) event.preventDefault()
  else submitted.set(form, event.timeStamp)
})
window.addEventListener("pageshow", () => { submitted = new WeakMap() }) // back to this page, from the browser's cache

// What the page asks for by itself, a live refresh and the logs it opens again, isn't the operator's activity: a page left
// open goes idle (CODE-DIALOG; owner, 2026-12-22; ApplicationController::PAGE_REFRESH). A press, a click (all that
// assistive technology may send) or a key just before is, and so are a form sent, however long its question was open, and a
// link pointed at: Turbo fetches it then, and a click on it makes no request of its own.
const ACTIVE_MS = 5000
let active = -Infinity
for (const type of ["pointerdown", "click", "keydown"]) document.addEventListener(type, () => { active = performance.now() }, { capture: true, passive: true })
document.addEventListener("turbo:before-fetch-request", ({ detail: { fetchOptions } }) => {
  if (performance.now() - active <= ACTIVE_MS || fetchOptions.method.toUpperCase() !== "GET" || fetchOptions.headers["X-Sec-Purpose"] === "prefetch") return
  fetchOptions.headers["X-Page-Refresh"] = "1"
})

// A live refresh leaves an open dialog as it is once the person has changed something in it: what they typed or chose, its
// focus, and what its script shows for that. The server checks all of it when it is sent. Nothing is stored: it goes with
// the dialog. One they haven't touched follows the refresh, as the page does.
const touched = new WeakSet()
const touch = ({ target }) => { const dialog = target.closest?.("dialog[open]"); if (dialog) touched.add(dialog) }
for (const type of ["input", "change"]) document.addEventListener(type, touch, { capture: true, passive: true })
document.addEventListener("click", (event) => { if (event.target.closest?.("button[type=button], summary")) touch(event) }, { capture: true, passive: true })
document.addEventListener("turbo:before-morph-element", (event) => { if (touched.has(event.target)) event.preventDefault() })
