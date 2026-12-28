# A merged change to a Terraform module that every tenant's root uses, and that no page shows as a difference (DNS-TTL): one Put it
# back for each tenant with instances, each planned and approved as any. ACTOR: the operator's email for the audit log.
#   bin/rails tenants:apply_main ACTOR=<email>
# Run again, it opens what it couldn't before, and none for a tenant whose own is open or was applied since SINCE.
#   bin/rails tenants:apply_main ACTOR=<email> SINCE=2026-12-28T18:00Z
namespace :tenants do
  desc "Open a change for each tenant with instances that applies main to it (ACTOR=<email> [SINCE=<time>])"
  task apply_main: :environment do
    actor = ConsoleMove.actor(ENV.fetch("ACTOR", nil))
    since = ENV["SINCE"].presence && Time.zone.parse(ENV["SINCE"])
    Tenant.current.ordered.where(key: Instance.current.where(in_git: true).select(:tenant)).each do |tenant|
      next puts("#{tenant.label}: done already.") if since && ChangeRequest.exists?([ "kind = 'put_back' AND state = 'applied' AND root = ? AND updated_at > ?", tenant.key, since ])

      form = PutBackRequest.new(tenant:, unseen: true)
      change = form.submit!(actor:)
      puts "#{tenant.label}: #{change ? "change ##{change.id}" : form.errors.full_messages.to_sentence}"
    end
  rescue ConsoleMove::Refused, ArgumentError => e
    abort "Refused: #{e.message}"
  end
end
