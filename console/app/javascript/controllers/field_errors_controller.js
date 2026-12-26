import { Controller } from "@hotwired/stimulus"

// Every form's errors (QA-FORMS, field_errors_helper.rb), once for the page. What the browser finds wrong as a form is
// sent is said in the console's own line under the field, not in the browser's bubble, and the first such field gets the
// focus. A line, the server's too, goes once its field is changed. A field's own words: data-ask when it is empty,
// data-rule when it doesn't fit its pattern.
export default class extends Controller {
  static targets = ["line"]

  // The server's first line is in view, not only the field that has the focus.
  connect() {
    requestAnimationFrame(() => this.show(this.element.querySelector(".field-error")))
  }

  show(error) {
    error?.scrollIntoView({ block: "nearest" })
  }

  // The browser asks each wrong field in turn, all before anything else runs.
  invalid(event) {
    const field = event.target
    event.preventDefault()
    if (!this.told) {
      this.told = new Set()
      setTimeout(() => {
        this.told = null
        this.show(document.getElementById(`${field.id}_error`))
      })
      field.focus()
    }
    const group = field.type === "radio" ? `${field.form?.id} ${field.name}` : field
    if (this.told.has(group)) return
    this.told.add(group)
    this.say(field)
  }

  changed(event) {
    this.element.querySelectorAll("[data-of]").forEach((error) => {
      if (!document.getElementById(error.dataset.of)?.contains(event.target)) return
      this.clear(error)
      this.dispatch("cleared")
    })
  }

  say(field) {
    const old = document.getElementById(`${field.id}_error`)
    if (old) this.clear(old)
    const error = this.lineTarget.content.firstElementChild.cloneNode(true)
    error.id = `${field.id}_error`
    error.querySelector("span > span").textContent = this.words(field)
    const set = field.type === "radio" && field.closest("fieldset")
    if (set) {
      set.id ||= `${field.id}_set`
      const legend = set.querySelector("legend")
      legend ? legend.after(error) : set.prepend(error) // over the choices, which may be many
    } else {
      this.box(field).after(error)
    }
    error.dataset.of = set ? set.id : field.id
    field.setAttribute("aria-invalid", "true")
    field.setAttribute("aria-describedby", `${error.id} ${field.getAttribute("aria-describedby") || ""}`.trim())
  }

  clear(error) {
    this.element.querySelectorAll(`[aria-describedby~="${error.id}"]`).forEach((field) => {
      const rest = field.getAttribute("aria-describedby").split(/\s+/).filter((id) => id !== error.id).join(" ")
      rest ? field.setAttribute("aria-describedby", rest) : field.removeAttribute("aria-describedby")
      field.removeAttribute("aria-invalid")
    })
    error.remove()
  }

  words(field) {
    const { validity, type } = field
    if (validity.customError) return field.validationMessage
    if (validity.badInput) return "Enter a number"
    if (validity.valueMissing) return field.dataset.ask || this.ask(field)
    if (validity.rangeUnderflow) return `Use ${field.min} or more`
    if (validity.rangeOverflow) return `Use ${field.max} or less`
    if (validity.stepMismatch) return "Use a whole number"
    if (type === "email") return "Enter an email address, such as name@example.com"
    return field.dataset.rule || "This doesn't fit"
  }

  ask({ type, tagName }) {
    if (type === "checkbox") return "Tick this to go on"
    if (type === "radio" || tagName === "SELECT") return "Choose one"
    return type === "number" ? "Enter a number" : "Fill this in"
  }

  // What the line goes under: the field with what is beside it, such as its unit, but not the label over it. Inside its
  // label, under the label: the line isn't part of the field's name.
  box(field) {
    const label = field.labels?.[0]
    if (label?.contains(field)) return label
    if (!label) return field.closest(".fd") || field
    let box = field
    while (!box.parentElement.contains(label)) box = box.parentElement
    return box
  }
}
