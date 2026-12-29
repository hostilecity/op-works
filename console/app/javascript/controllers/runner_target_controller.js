import { Controller } from "@hotwired/stimulus"

// The GitHub runner's install and Change registration dialogs (RUNNER-REGISTRATION-SCOPE): a user account offers one
// repository only; the repository list shows the chosen account's repositories, and only for One repository. On
// Change registration, one line says what the change does to the runners. The server checks the choice again, so
// without script the dialog still works, with every repository listed.
//
// found: the part a Refresh brings again (instances/_runner_repositories), with the accounts and repositories read then. What was chosen stays.
export default class extends Controller {
  static targets = ["account", "org", "orgWords", "repositoryField", "repository", "found", "access", "count", "labels", "words"]
  static values = { instance: String, target: String, count: Number, labels: String }

  initialize() {
    this.known = new Map()
  }

  connect() {
    this.note()
  }

  foundTargetConnected() {
    const chosen = this.accountTarget.value
    this.accountTarget.replaceChildren(...this.accounts().map(({ login, label }) => new Option(label, login)))
    this.accountTarget.value = chosen
    this.account()
  }

  // Read each time: a live refresh of the page changes them in place. A chosen account that is gone from them stays chosen, and says so:
  // another in its place would be another target.
  accounts() {
    const found = JSON.parse(this.foundTarget.dataset.accounts)
    found.forEach((account) => this.known.set(account.login, account))
    const chosen = this.accountTarget.value
    if (found.some(({ login }) => login === chosen)) return found
    return [...found, { ...this.known.get(chosen), login: chosen, label: `${chosen} · not found`, access: null, repositories: [] }]
  }

  chosenAccount() {
    return this.accounts().find(({ login }) => login === this.accountTarget.value)
  }

  account() {
    const { login, org, access } = this.chosenAccount()
    this.orgTarget.hidden = !org
    this.orgWordsTarget.textContent = `Any of ${login}'s repositories can use it.`
    if (!org) this.element.querySelector("#runner_scope_repo").checked = true
    this.accessTarget.parentElement.hidden = !access
    if (access) this.accessTarget.href = access
    this.registeredTo()
  }

  // Not named scope: Stimulus has a scope of its own on every controller, and none starts without it.
  registeredTo() {
    this.list()
    const one = this.element.querySelector("#runner_scope_repo").checked
    this.repositoryFieldTarget.hidden = !one
    this.repositoryTarget.required = one
    this.note()
  }

  // The chosen account's repositories and no other's, which would be another target. Not by hidden, which Safari ignores on an option.
  // None is chosen for the person.
  list() {
    const chosen = this.repositoryTarget.value
    const own = this.chosenAccount().repositories
    this.repositoryTarget.replaceChildren(new Option(own.length ? "Choose a repository" : "No repositories", ""), ...own.map(([label, name]) => new Option(label, name)))
    this.repositoryTarget.value = own.some(([, name]) => name === chosen) ? chosen : ""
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
