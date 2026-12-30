# A PostgreSQL app user's password that the console makes (MADE-PASSWORD, FR-4.3, AC-4.3; ADR 0003 as amended; owner,
# 2026-12-28), when no saved secret is chosen. Made in the web app under the request lock, sealed to the worker at once
# (ServiceSecret) in the transaction that opens the change, and shown once, in the answer to the request that opened it
# (ShowsMadePassword). Kept in memory for that request alone: nothing here prints it, and only value gives it.
class MadePassword
  ROLE = "postgres".freeze
  INPUT = "app_password".freeze
  # The field that says which: CHOICE is MAKE, or "saved" for the secret named in INPUT.
  CHOICE = "app_password_choice".freeze
  # INPUT's text for one to make. No secret can have this name (ServiceCatalog::ENV_NAME).
  MAKE = "make".freeze
  LENGTH = 32
  NO_CODE = "Nothing was opened: making a password needs your authenticator code. Try again.".freeze

  # Where the app finds the database: a container on the same instance reaches it by the container's name, on a Docker network they
  # share, and nothing else does unless apps on other instances may use it (PostgresUse), by its instance's name (host). That is Kamal's when the install names it, else the compose project's own
  # (ansible/roles/postgres/templates/postgres-compose.yml.j2).
  HOST = "postgres".freeze
  PORT = 5432
  OWN_NETWORK = "postgres_postgres_net".freeze

  attr_reader :secret_name, :value, :user, :databases, :network, :host

  def self.input?(role, input) = role == ROLE && input == INPUT

  # A service's inputs as typed, with the choice taken into the password's own field.
  def self.typed(role, inputs)
    return inputs unless role == ROLE && inputs.key?(CHOICE)

    inputs.except(CHOICE).merge(inputs[CHOICE] == MAKE ? { INPUT => MAKE } : {})
  end

  def self.asked?(services) = services.dig(ROLE, INPUT) == { "secret" => MAKE }

  # The services with the made secret's name in the password's place.
  def self.named(services, name) = services.merge(ROLE => services[ROLE].merge(INPUT => { "secret" => name }))

  # The name the next one would get: from the app's user, with a number when it is taken.
  def self.next_name(services) = names(services).find { !taken?(_1) }

  # Makes one and saves it, sealed, under the first name that is free. Never replaces a secret, also not one that somebody
  # saves at this moment. Under the request lock, in the change's transaction, so a change that isn't opened leaves none.
  # host: the instance's DNS name.
  def self.make!(services, actor:, host: nil)
    value = SecureRandom.alphanumeric(LENGTH)
    name = names(services).find { !taken?(_1) && ServiceSecret.add(name: _1, value:, actor:) }
    new(secret_name: name, value:, user: services[ROLE]["app_user"], databases: services[ROLE]["app_databases"], network: services[ROLE]["kamal_network"] || OWN_NETWORK, host: (host if PostgresUse.others?(services)))
  end

  def self.names(services)
    user = services[ROLE]["app_user"].to_s.upcase.gsub(/[^A-Z0-9_]/, "").sub(/\A[^A-Z]+/, "").first(40).presence || "APP"
    first = "#{user}_DB_PASSWORD"
    first = "APP_#{first}" if Runs::AnsibleWork::RESERVED_ENV.match?(first)
    Enumerator.produce(1, &:succ).lazy.map { |number| number == 1 ? first : "#{first}_#{number}" }
  end

  # Saved, or named by an instance's services or by an open change though it isn't saved any more: that one would get this password.
  def self.taken?(name) = ServiceSecret.exists?(name:) || ServiceSecret.users.key?(name)
  private_class_method :names, :taken?

  def initialize(secret_name:, value:, user:, databases:, network:, host: nil)
    @secret_name = secret_name
    @value = value
    @user = user
    @databases = databases
    @network = network
    @host = host
  end

  def inspect = "#<MadePassword #{secret_name}>"
  alias to_s inspect
end
