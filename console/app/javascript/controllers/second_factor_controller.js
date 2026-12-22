import { Controller } from "@hotwired/stimulus"

const HEADER = "X-Second-Factor" // AnswersScript
const ANSWER_WITHIN_MS = 45000 // then it counts as no answer, so a stalled connection never holds the dialog

// The dialog that asks for an authenticator code (CODE-DIALOG, FR-S.2). It takes every form marked data-second-factor:
// posts it as it is to its own action, first without a code, and does what the server answers. The server alone decides
// whether a code is needed, and either refuses with nothing done or has done the action, so a page never has to know, and
// a code is only ever sent with the action it is for. Until the action goes through, the form behind stays as it was.
//
// Without this script the form posts as a plain form, and the refused page has a box of its own.
export default class extends Controller {
  static targets = ["title", "codePart", "code", "recoveryPart", "recovery", "problem", "problemWords", "checking", "message", "switch", "closer", "continue", "enrol", "reload"]

  // A marked form is submitted (after the browser's own checks of its fields).
  asked(event) {
    const form = event.target
    if (event.defaultPrevented || !form.matches("form[data-second-factor]")) return

    event.preventDefault()
    if (this.form) return // one at a time: a double press does it once

    this.form = form
    this.button = event.submitter
    this.#busy(true)
    this.#post()
  }

  // Every answer to a post is one of these (AnswersScript). No answer, or a page that isn't the console's, may still have
  // gone through: it is never sent again by itself.
  async #post(code) {
    this.posting = true
    const body = new FormData(this.form, this.button)
    if (code) body.set("second_factor_code", code)
    let response, answer
    try {
      response = await fetch(this.form.getAttribute("action"), { method: "POST", body, headers: { [HEADER]: "ask" }, redirect: "manual", credentials: "same-origin",
                                                                             signal: AbortSignal.timeout(ANSWER_WITHIN_MS) })
      if (response.headers.get(HEADER) !== "answer") throw new Error("not the console's answer")
      answer = response.headers.get("Content-Type").includes("json") ? await response.json() : await response.text()
    } catch {
      this.posting = false
      return this.#say("No answer", "The console didn't answer. This may have gone through: check before you try again.", "Check")
    }

    if (answer.location) return this.#go(answer.location)
    if (typeof answer === "string") return this.#draw(answer)

    this.posting = false
    if (answer.ended) return this.#say("Your session ended", "Nothing was done. Reload and sign in again.", "Reload")
    this.#refused(answer, code)
  }

  #refused({ status, words, problem }, code) {
    if (status === "locked") return this.#say("Codes are locked", problem)
    if (status === "not_enrolled") return this.#say("Set up an authenticator first", `You need an authenticator app to ${words}.`, "Set one up")

    this.titleTarget.textContent = `Enter your code to ${words}`
    this.rejected = code
    this.#show(this.recoveryPartTarget.hidden ? "code" : "recovery")
    this.problemWordsTarget.textContent = problem || ""
    this.problemTarget.hidden = !problem
    this.field.value = ""
    this.field.setAttribute("aria-invalid", Boolean(problem))
    this.#open()
    this.field.focus()
  }

  // The sixth digit sends it, typed, pasted or filled in by a phone; not the one just refused, which Enter still sends.
  typed() {
    const digits = this.codeTarget.value.replace(/[\s-]/g, "")
    if (/^\d{6}$/.test(digits) && digits !== this.rejected) this.#send(digits)
  }

  send(event) {
    event.preventDefault()
    const code = this.field.value.replace(/[\s-]/g, "")
    if (this.recoveryPartTarget.hidden ? /^\d{6}$/.test(code) : code) this.#send(code)
  }

  #send(code) {
    if (this.posting || !this.form) return

    this.#checking(true)
    this.#post(code)
  }

  switch() {
    this.problemTarget.hidden = true
    this.#show(this.recoveryPartTarget.hidden ? "recovery" : "code")
    this.field.focus()
  }

  reload() {
    window.location.reload()
  }

  // Cancel, Close, Escape and a click outside: off while a code is checked, since closing then would hide whether it was done.
  dismiss() {
    if (!this.posting) this.element.close()
  }

  cancel(event) {
    if (this.posting) event.preventDefault()
  }

  escape(event) {
    if (this.posting) event.preventDefault()
  }

  backdrop(event) {
    if (event.target === this.element) this.dismiss()
  }

  // Closed: the form is as it was, with the focus on the button that was pressed. A browser may close it by itself (a
  // phone's Back, twice): not while a code is checked.
  closed() {
    if (this.posting) return this.element.showModal()

    const button = this.button
    this.reset()
    button?.focus()
  }

  // Also as the page goes, so that Back never shows it half way.
  reset() {
    this.posting = false
    this.#busy(false)
    this.#checking(false)
    this.codeTarget.value = this.recoveryTarget.value = ""
    this.recoveryPartTarget.hidden = true
    this.form = this.button = this.rejected = null
    if (this.element.open) this.element.close()
    this.#release()
  }

  // A live page's refresh waits while a form here is on its way or the dialog is open, so nothing behind it is redrawn.
  hold(event) {
    if (!this.form || event.target.getAttribute("action") !== "refresh") return

    event.preventDefault()
    this.held = true
  }

  // One already fetched when the button was pressed.
  holdRender(event) {
    if (!this.form || event.detail.renderMethod !== "morph") return

    event.preventDefault()
    this.resume = event.detail.resume
  }

  #release() {
    const { held, resume } = this
    this.held = this.resume = null
    resume?.()
    if (held) window.Turbo.session.refresh(document.baseURI)
  }

  // Done, or refused with its reason on that page. A full load, never Turbo's: what was typed here is in no cache. Going to
  // this same address with only its # part changed wouldn't load it.
  #go(location) {
    this.form.querySelectorAll("[data-secret]").forEach((field) => { field.value = "" })
    const to = new URL(location, document.baseURI)
    if (to.hash && to.pathname + to.search === window.location.pathname + window.location.search) {
      window.history.replaceState(window.history.state, "", to)
      window.location.reload()
    } else {
      window.location.assign(to)
    }
  }

  // A page as the answer: in place of this one, as a browser would after a plain post, but Reload never posts again.
  #draw(html) {
    const page = new DOMParser().parseFromString(html, "text/html")
    this.reset()
    document.title = page.title
    for (const name of ["turbo-cache-control", "csrf-token"]) {
      document.head.querySelector(`meta[name="${name}"]`)?.remove()
      const meta = page.head.querySelector(`meta[name="${name}"]`)
      if (meta) document.head.append(meta)
    }
    document.body.replaceWith(page.body)
    window.scrollTo(0, 0)
    document.querySelector("body [autofocus]")?.focus()
  }

  // What can't be put right here, with at most one way on.
  #say(title, words, way) {
    this.titleTarget.textContent = title
    this.messageTarget.textContent = words
    this.messageTarget.className = { Reload: "svc-callout", Check: "svc-callout", "Set one up": "" }[way] ?? "svc-callout bad"
    this.reloadTarget.textContent = way
    this.#show("message", way)
    this.#open()
    ;[this.reloadTarget, this.enrolTarget, this.closerTargets[1]].find((button) => !button.hidden).focus()
  }

  #show(part, way) {
    this.#checking(false)
    this.codePartTarget.hidden = part !== "code"
    this.recoveryPartTarget.hidden = part !== "recovery"
    this.continueTarget.hidden = part !== "recovery"
    this.messageTarget.hidden = part !== "message"
    this.switchTarget.hidden = part === "message"
    if (part === "message") this.problemTarget.hidden = true
    this.switchTarget.textContent = part === "recovery" ? "Use a 6-digit code" : "Use a recovery code"
    this.enrolTarget.hidden = way !== "Set one up"
    this.reloadTarget.hidden = !["Reload", "Check"].includes(way)
    this.closerTargets[1].textContent = part === "message" && way !== "Set one up" ? "Close" : "Cancel"
  }

  #open() {
    this.#busy(false)
    if (!this.element.open) this.element.showModal()
  }

  #busy(on) {
    if (!this.button) return

    this.button.toggleAttribute("data-busy", on)
    if (on) this.button.setAttribute("aria-disabled", "true")
    else this.button.removeAttribute("aria-disabled")
  }

  #checking(on) {
    this.checkingTarget.hidden = !on
    if (on) this.problemTarget.hidden = true
    this.codeTarget.readOnly = this.recoveryTarget.readOnly = on
    for (const button of [...this.closerTargets, this.switchTarget, this.continueTarget]) button.disabled = on
  }

  get field() {
    return this.recoveryPartTarget.hidden ? this.codeTarget : this.recoveryTarget
  }
}
