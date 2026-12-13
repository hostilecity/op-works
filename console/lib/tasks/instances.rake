# Protection by hand on the console VM (P1-IMPORT, FR-1.2), until the Instances page offers it with a second factor.
#   bin/rails instances:protect TENANT=legacy/platform NAME=lb
#   bin/rails instances:unprotect TENANT=legacy/platform NAME=lb
namespace :instances do
  %w[protect unprotect].each do |action|
    desc "#{action.capitalize} an instance: a protected one is never retired or shrunk, and a plan destroying it is refused"
    task action => :environment do
      instance = Instance.current.find_by(tenant: ENV.fetch("TENANT"), name: ENV.fetch("NAME"))
      abort "No instance #{ENV['NAME']} in #{ENV['TENANT']}: refresh the Instances page first" unless instance

      changed = instance.protect!(action == "protect", actor: Audit::SYSTEM)
      puts changed ? "#{instance.audit_label} is #{action == 'protect' ? 'protected' : 'no longer protected'}." : "No change."
    end
  end
end
