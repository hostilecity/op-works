# An instance's services file by hand, from a checkout of the repository (P4-ROLES, #50), until P4-INSTALL's form writes
# them through change requests. Commit the result through a pull request, as any generated file.
#   bin/rails services:write PROJECT=platform NAME=runner \
#     SERVICES='{"docker":{},"github_runner":{"repository":"hostilecity/op-works","labels":["op-works-deploy"],
#                "registration_token":{"secret":"RUNNER_REGISTRATION_TOKEN"}}}'
namespace :services do
  desc "Write tf-config/projects/PROJECT/instance_NAME.services.yml from SERVICES (JSON), checked against the catalog"
  task write: :environment do
    root = Pathname(ENV.fetch("ROOT", Rails.root.join("..").to_s))
    catalog = ServiceCatalog.new(root)
    file = Generated::ServicesFile.new(project: ENV.fetch("PROJECT"), name: ENV.fetch("NAME"), services: JSON.parse(ENV.fetch("SERVICES")), catalog:)
    abort "No instance #{file.name} in #{file.project}: its instance file comes first" unless root.join(file.path.sub(/\.services\.yml\z/, ".tf")).file?

    target = root.join(file.path)
    existing = target.file? ? target.read : nil
    abort "#{file.path} was edited by hand or isn't the console's: not overwriting it" unless %i[absent intact].include?(Generated::Header.state(existing))

    target.write(file.content)
    puts "Wrote #{file.path}."
  rescue ServiceCatalog::Invalid, ArgumentError, JSON::ParserError => e
    abort "Refused: #{e.message}"
  end
end
