# A merged change to a Terraform module that every tenant's root uses, and that no page shows as a difference (DNS-TTL): one Put it
# back for each tenant with instances, each planned and approved as any. ACTOR: the operator's email, whose changes they are.
#   bin/rails tenants:apply_main ACTOR=<email>
# Run again, it opens what it couldn't before, and none for a tenant whose own is open or was applied since SINCE, which is UTC
# unless it names a zone.
#   bin/rails tenants:apply_main ACTOR=<email> SINCE=2026-12-28T18:00
namespace :tenants do
  desc "Open a change for each tenant with instances that applies main to it (ACTOR=<email> [SINCE=<time, UTC>])"
  task apply_main: :environment do
    abort "Refused: pass ACTOR=<an operator's email>" if ENV["ACTOR"].blank?
    actor = ConsoleMove.actor(ENV["ACTOR"])
    since = ENV["SINCE"].presence && (Time.find_zone!("UTC").parse(ENV["SINCE"]) or raise ArgumentError, "SINCE isn't a time")
    puts "Leaving out what was applied since #{since.utc.strftime('%Y-%m-%d %H:%M')} UTC." if since
    Tenant.current.ordered.where(key: Instance.current.where(in_git: true).select(:tenant)).each do |tenant|
      next puts("#{tenant.label}: done already.") if since && ChangeRequest.exists?([ "kind = 'put_back' AND state = 'applied' AND root = ? AND updated_at > ?", tenant.key, since ])

      form = PutBackRequest.new(tenant:, unseen: true)
      change = form.submit!(actor:)
      # What it puts back besides, as the tenant's page shows it.
      others = TenantDifferences.new(tenant).size
      puts "#{tenant.label}: #{change ? "change ##{change.id}, #{others.zero? ? 'no' : others} other #{'difference'.pluralize(others)}" : form.errors.full_messages.to_sentence}"
    end
  rescue ConsoleMove::Refused, ArgumentError => e
    abort "Refused: #{e.message}"
  end
end
