import { Controller } from "@hotwired/stimulus"
import { makePair } from "ssh_key"

// A tenant's deploy key (SSH-KEYS), made here: only its public half is sent. The private half is in this object alone, until the
// page is left: never in the page, an address, storage or a request. The public half is saved first, so a file that was
// downloaded always belongs to a key the console knows. Without Ed25519 in the browser, a public key is pasted instead.
export default class extends Controller {
  static targets = ["before", "after", "make", "paste", "typed", "fingerprint", "copy", "error"]
  static values = { url: String, replaces: String, file: String }

  async connect() {
    if (!this.hasMakeTarget) return
    if (!(await this.able())) return (this.pasteTarget.open = true)
    this.makeTarget.hidden = false
    if (this.pasteTarget.hasAttribute("data-only-without")) this.pasteTarget.hidden = true
  }

  disconnect() {
    this.pair = null
  }

  async able() {
    try {
      await crypto.subtle.generateKey("Ed25519", false, ["sign", "verify"])
      return true
    } catch {
      return false
    }
  }

  async make() {
    this.say("")
    this.makeTarget.disabled = true
    try {
      const pair = await makePair(this.fileValue)
      const response = await fetch(this.urlValue, {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "" },
        body: JSON.stringify({ public_key: pair.publicKey, fingerprint: pair.fingerprint, replaces: this.replacesValue })
      })
      if (response.status !== 201) return this.say((await response.json().catch(() => ({}))).error || "It wasn't saved. Reload the page and try again")
      this.pair = pair
      this.made()
    } catch {
      this.say("Couldn't reach the console. Try again")
    } finally {
      this.makeTarget.disabled = false
    }
  }

  made() {
    this.fingerprintTarget.textContent = `${this.pair.fingerprint.slice(0, 15)}…`
    this.copyTarget.hidden = !navigator.clipboard
    this.beforeTarget.hidden = true
    this.afterTarget.hidden = false
    this.afterTarget.focus()
    this.ready()
    this.download()
  }

  // The request around it can be sent now, with this key.
  ready() {
    const form = this.element.closest("form")
    if (!form) return
    form.querySelector("#deploy_key_seen").value = this.pair.fingerprint
    form.querySelectorAll("[data-needs-key]").forEach((words) => words.remove())
    form.querySelectorAll("[data-has-key]").forEach((words) => { words.hidden = false })
    const send = form.querySelector("#continue")
    if (send) send.disabled = false
  }

  download() {
    const url = URL.createObjectURL(new Blob([this.pair.privateKey], { type: "application/octet-stream" }))
    const link = Object.assign(document.createElement("a"), { href: url, download: this.fileValue })
    document.body.append(link)
    link.click()
    link.remove()
    setTimeout(() => URL.revokeObjectURL(url), 60000)
  }

  // Whole, with its last line break: OpenSSH may refuse a key without it.
  async copy() {
    try {
      await navigator.clipboard.writeText(this.pair.privateKey)
      this.copyTarget.textContent = "Copied"
    } catch {
      this.copyTarget.textContent = "Couldn't copy it"
    }
    setTimeout(() => { this.copyTarget.textContent = "Copy" }, 2000)
  }

  // A private key pasted by mistake never leaves the page.
  check(event) {
    if (!this.typedTarget.value.includes("PRIVATE KEY")) return
    event.preventDefault()
    this.typedTarget.value = ""
    this.say("That's a private key. It wasn't kept. Paste the one that ends in .pub")
  }

  say(words) {
    this.errorTarget.textContent = words
    this.errorTarget.hidden = words === ""
  }
}
