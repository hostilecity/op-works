# An instance's services file by hand, from a checkout of the repository (P4-ROLES, #50), until P4-INSTALL's form writes
# them through change requests. Commit the result through a pull request, as any generated file.
#   bin/rails services:write TENANT=legacy/platform NAME=runner \
#     SERVICES='{"docker":{},"github_runner":{"repository":"hostilecity/op-works","labels":["op-works-deploy"],
#                "registration_token":{"secret":"RUNNER_REGISTRATION_TOKEN"}}}'
namespace :services do
  desc "Write instance_NAME.services.yml in TENANT's root (a tenant's key) from SERVICES (JSON), checked against the catalog"
  task write: :environment do
    root = Pathname(ENV.fetch("ROOT", Rails.root.join("..").to_s))
    catalog = ServiceCatalog.new(root)
    services = JSON.parse(ENV.fetch("SERVICES"))
    abort "Refused: SERVICES must be a JSON object of services and their inputs" unless services.is_a?(Hash) && services.values.all? { _1.is_a?(Hash) }

    file = Generated::ServicesFile.new(tenant: ENV.fetch("TENANT"), name: ENV.fetch("NAME"), services:, catalog:)
    abort "No instance #{file.name} in #{file.tenant}: its instance file comes first" unless root.join(file.path.sub(/\.services\.yml\z/, ".tf")).file?

    target = root.join(file.path)
    abort "#{file.path} is a symlink: not writing through it" if target.symlink? # R118-13
    existing = target.file? ? target.read : nil
    abort "#{file.path} was edited by hand or isn't the console's: not overwriting it" unless %i[absent intact].include?(Generated::Header.state(existing))

    target.write(file.content)
    puts "Wrote #{file.path}."
  rescue ServiceCatalog::Invalid, ArgumentError, JSON::ParserError => e
    abort "Refused: #{e.message}"
  end
end
