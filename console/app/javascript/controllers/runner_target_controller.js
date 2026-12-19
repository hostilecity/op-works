import { Controller } from "@hotwired/stimulus"

// The GitHub runner's install and Change registration dialogs (RUNNER-REGISTRATION-SCOPE): a user account offers one
// repository only; the repository list shows the chosen account's repositories, and only for One repository. On
// Change registration, one line says what the change does to the runners. The server checks the choice again, so
// without script the dialog still works, with every repository listed.
export default class extends Controller {
  static targets = ["account", "org", "orgWords", "repositoryField", "repository", "count", "labels", "words"]
  static values = { instance: String, target: String, count: Number, labels: String }

  connect() {
    this.account()
  }

  account() {
    if (!this.hasAccountTarget) return this.note()
    const option = this.accountTarget.selectedOptions[0]
    const login = option ? option.value : ""
    const org = option && option.dataset.type === "Organization"
    this.orgTarget.hidden = !org
    this.orgWordsTarget.textContent = `Any of ${login}'s repositories can use it.`
    if (!org) this.element.querySelector("#runner_scope_repo").checked = true
    const options = Array.from(this.repositoryTarget.options)
    options.forEach((choice) => { choice.hidden = choice.dataset.account !== login })
    if (this.repositoryTarget.selectedOptions[0]?.hidden) {
      const first = options.find((choice) => !choice.hidden)
      if (first) first.selected = true
    }
    this.scope()
  }

  scope() {
    this.repositoryFieldTarget.hidden = !this.element.querySelector("#runner_scope_repo").checked
    this.note()
  }

  // What the change does: every runner re-registers for a new target or labels; a smaller count removes the last ones.
  note() {
    if (!this.hasWordsTarget) return
    const count = parseInt(this.countTarget.value, 10) || 0
    const labels = this.labelsTarget.value.split(/[\s,]+/).filter(Boolean).join(",")
    let words = ""
    if (this.chosenTarget() !== this.targetValue || labels !== this.labelsValue) {
      words = "Each runner re-registers after its running job."
    } else if (count < this.countValue && count > 0) {
      const names = []
      for (let n = this.countValue; n > count; n--) names.push(`${this.instanceValue}-${n}`)
      words = names.length === 1 ? `${names[0]} is removed after its running job.` : `${names.join(", ")} are removed after their running jobs.`
    } else if (count > this.countValue) {
      words = count === this.countValue + 1 ? `${this.instanceValue}-${count} is added.` : `${this.instanceValue}-${this.countValue + 1} to ${this.instanceValue}-${count} are added.`
    }
    this.wordsTarget.textContent = words
  }

  chosenTarget() {
    if (!this.hasAccountTarget) return this.targetValue
    if (this.element.querySelector("#runner_scope_org")?.checked) return `org:${this.accountTarget.value}`
    return `repo:${this.repositoryTarget.value}`
  }
}
