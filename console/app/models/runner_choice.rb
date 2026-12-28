# What the runner's dialog offers (RUNNER-REGISTRATION-SCOPE): the accounts the GitHub App is installed on and their repositories, as
# they were last read, and what the runner is registered to now even when that isn't among them: a repository renamed since, or taken
# from the app. It stays chosen, so changing only the count leaves it, and the new name is beside it.
class RunnerChoice
  NOT_FOUND = " · not found".freeze

  # current: the RunnerTarget main has, or nil for an install. typed: the target as a refused form had it, or nil: its account stays
  # chosen too, as another in its place would be another target.
  def initialize(accounts:, current: nil, typed: nil)
    @found = accounts
    @current = current
    @kept = { current&.account => current&.org?, typed&.dig(:account).to_s => typed&.dig(:scope) == "org" }.select { |login, _| login.present? }
  end

  def accounts
    @accounts ||= @kept.reduce(@found) do |all, (login, org)|
      next all if all.any? { _1.login.casecmp?(login) }

      [ *all, Integrations::GithubApp::Account.new(login:, type: org ? "Organization" : "User", repositories: [], id: nil) ]
    end
  end

  def account(login) = accounts.find { _1.login.casecmp?(login.to_s) }

  def account_label(account) = "#{account.login}#{@found.include?(account) ? " · #{account.org? ? 'Organization' : 'User'}" : NOT_FOUND}"

  # An account's repositories: [[words, name]].
  def repositories(account)
    names = account.repositories.map { [ _1, _1 ] }
    return names if @current.nil? || @current.org? || !account.login.casecmp?(@current.account) || account.repositories.include?(@current.name)

    [ [ "#{@current.name}#{NOT_FOUND}", @current.name ], *names ]
  end

  # For runner_target_controller.js.
  def as_json(*) = accounts.map { { login: _1.login, label: account_label(_1), org: _1.org?, access: _1.access_url, repositories: repositories(_1) } }
end
