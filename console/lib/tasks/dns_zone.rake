# VM-DNS-ZONE's conversion (ADR 0023 point 6), on a checkout of the repository: every current instance file names its
# DNS zone, rendered again by the console from its last values, and every change and instance recorded without a zone is
# given it, so old changes still render and resizes and moves can use them. Idempotent: run it again after the merge to
# backfill what was recorded since.
#
# ROOT is the checkout. It defaults to the repository around the console, which a development checkout has; in the
# console's image (Kamal) there is none, so pass ROOT=<a checkout of op-works>, cloned anywhere the container can read:
#   bin/rails tenants:convert_dns_zone ROOT=/path/to/op-works
namespace :tenants do
  desc "Give every instance file, change and instance the zone Cloudflare names for shared.tfvars' cloudflare_zone_id (ROOT=<checkout>)"
  task convert_dns_zone: :environment do
    result = Generated::DnsZoneConversion.new(root: ENV.fetch("ROOT", Rails.root.join("..").to_s)).call
    result.written.each { puts "Wrote #{_1}." }
    puts "Gave #{result.changes} recorded changes and #{result.instances} instances' recorded values the zone #{result.zone}." if (result.changes + result.instances).positive?
    puts "Nothing to convert." if result.written.empty? && (result.changes + result.instances).zero?
  rescue Generated::DnsZoneConversion::Refused => e
    abort "Refused: #{e.message}"
  end
end
