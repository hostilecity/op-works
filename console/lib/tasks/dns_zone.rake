# VM-DNS-ZONE's conversion (ADR 0023 point 6), once, on a checkout of main: every current instance file names its DNS
# zone, rendered again by the console from its last values. Commit the result in the same pull request as the module
# change and the roots' variables; each VM root must then plan with no changes.
#   bin/rails tenants:convert_dns_zone ROOT=/path/to/op-works
namespace :tenants do
  desc "Render every instance file again with dns_zone, the zone Cloudflare names for shared.tfvars' cloudflare_zone_id"
  task convert_dns_zone: :environment do
    written = Generated::DnsZoneConversion.new(root: ENV.fetch("ROOT", Rails.root.join("..").to_s)).call
    puts written.empty? ? "Nothing to convert." : written.map { "Wrote #{_1}." }
  rescue Generated::DnsZoneConversion::Refused => e
    abort "Refused: #{e.message}"
  end
end
