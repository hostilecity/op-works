# VM-ONE-SHAPE's conversion (ADR 0023 point 9), on a checkout of the repository: every current instance file calls the
# one modules/vm with its disk_label, rendered again by the console from its last values and the label the root's last
# plan found in state, and every change and instance recorded without a label is given it, so old changes still render
# and resizes and moves can use them. Refused while a change of an instance file is open. Idempotent: run it again after
# the merge to backfill what was recorded since.
#
# ROOT is the checkout. It defaults to the repository around the console, which a development checkout has; in the
# console's image (Kamal) there is none, so pass ROOT=<a checkout of op-works>, cloned anywhere the container can read:
#   bin/rails vms:convert_one_shape ROOT=/path/to/op-works
namespace :vms do
  desc "Write every instance file in the one VM shape, with its disk label, and label every recorded change and instance (ROOT=<checkout>)"
  task convert_one_shape: :environment do
    result = Generated::OneShapeConversion.new(root: ENV.fetch("ROOT", Rails.root.join("..").to_s)).call
    result.written.each { puts "Wrote #{_1}." }
    puts "Gave #{result.changes} recorded changes and #{result.instances} instances' recorded values a disk label." if (result.changes + result.instances).positive?
    puts "Nothing to convert." if result.written.empty? && (result.changes + result.instances).zero?
  rescue Generated::OneShapeConversion::Refused => e
    abort "Refused: #{e.message}"
  end
end

# FLEET-AGENT-VAR-CLEANUP's rewrite, on a checkout of the repository, in two runs (Generated::FleetAgentConversion):
# first, every current instance file that still sets fleet_agent (written before FLEET-AGENT-SERVICE) rendered again by
# the console from its last values without that line, files only; then, once that pull request is merged, with
# CLEAN_VALUES=1 on a checkout of the new main, fleet_agent taken out of those instances' recorded values and their last
# merged change, so resizes and moves don't write it back. Refused while a change of an instance file is open.
# ROOT as for vms:convert_one_shape:
#   bin/rails vms:drop_fleet_agent ROOT=/path/to/op-works
#   bin/rails vms:drop_fleet_agent ROOT=/path/to/op-works CLEAN_VALUES=1
namespace :vms do
  desc "Write every instance file that still sets fleet_agent without it; with CLEAN_VALUES=1, after the merge, clean the recorded values (ROOT=<checkout>)"
  task drop_fleet_agent: :environment do
    result = Generated::FleetAgentConversion.new(root: ENV.fetch("ROOT", Rails.root.join("..").to_s), clean: ENV["CLEAN_VALUES"] == "1").call
    result.written.each { puts "Wrote #{_1}." }
    puts "Took fleet_agent out of #{result.instances} instances' recorded values and #{result.changes} recorded changes." if (result.changes + result.instances).positive?
    puts "Nothing to do." if result.written.empty? && (result.changes + result.instances).zero?
  rescue Generated::FleetAgentConversion::Refused => e
    abort "Refused: #{e.message}"
  end
end
