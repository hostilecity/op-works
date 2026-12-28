# A merged change to a Terraform module that every tenant's root uses, and that no page shows as a difference (DNS-TTL): one Put it
# back for all the tenants with instances, under one approval (PutBackSeveralRequest). ACTOR: the operator's email, whose change it is.
#   bin/rails tenants:apply_main ACTOR=<email>
# Run again, it is for the tenants that were left out, and not for one that is being put back or was since SINCE, which is UTC unless
# it names a zone.
#   bin/rails tenants:apply_main ACTOR=<email> SINCE=2026-12-28T18:00
namespace :tenants do
  desc "Open one change that applies main to every tenant with instances (ACTOR=<email> [SINCE=<time, UTC>])"
  task apply_main: :environment do
    abort "Refused: pass ACTOR=<an operator's email>" if ENV["ACTOR"].blank?
    actor = ConsoleMove.actor(ENV["ACTOR"])
    since = ENV["SINCE"].presence && (Time.find_zone!("UTC").parse(ENV["SINCE"]) or raise ArgumentError, "SINCE isn't a time")
    puts "Leaving out what was applied since #{since.utc.strftime('%Y-%m-%d %H:%M')} UTC." if since
    done, wanted = Tenant.current.ordered.where(key: Instance.current.where(in_git: true).select(:tenant)).partition { since && ChangeRequest.putting_back(_1.key).exists?(state: "applied", updated_at: since..) }
    done.each { puts "#{_1.label}: done already" }
    form = PutBackSeveralRequest.new(tenants: wanted)
    change = form.submit!(actor:)
    form.refused.each { |tenant, why| puts "#{tenant.label}: left out. #{why}" }
    # What it puts back besides, as each tenant's page shows it.
    form.tenants.each { |tenant| puts "#{tenant.label}: #{(others = TenantDifferences.new(tenant).size).zero? ? 'no' : others} other #{'difference'.pluralize(others)}" } if change
    puts change ? "Change ##{change.id}: #{ChangeTitle.new(change).now}" : "Nothing was opened. #{form.errors.full_messages.to_sentence}"
  rescue ConsoleMove::Refused, ArgumentError => e
    abort "Refused: #{e.message}"
  end
end
