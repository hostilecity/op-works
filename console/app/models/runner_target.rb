# A GitHub runner install's one target (RUNNER-REGISTRATION-SCOPE, FR-4.1): an organization (org:<login>) or one
# repository (repo:<owner>/<name>), as its services file holds it, with the install's runners named <instance>-<n>.
RunnerTarget = Data.define(:kind, :name) do
  def self.parse(text)
    match = ServiceCatalog::RUNNER_TARGET.match(text.to_s) or return nil
    kind, name = match[0].split(":", 2)
    new(kind:, name:)
  end

  # The install's runner names: <instance>-1 to <instance>-<count>, as the role names them.
  def self.names(instance, count) = (1..count.to_i).map { "#{instance}-#{_1}" }

  def org? = kind == "org"

  def to_s = "#{kind}:#{name}"

  # The account the GitHub App is installed on: the organization, or the repository's owner.
  def account = org? ? name : name.split("/").first

  # The repository's own name, for narrowing a token to it (nil for an organization).
  def repository_name = org? ? nil : name.split("/", 2).last

  def url = "https://github.com/#{name}"

  # The target's API path, for its runners and their tokens.
  def api_path = org? ? "/orgs/#{name}" : "/repos/#{name}"
end
