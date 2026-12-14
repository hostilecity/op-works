# The console's own move into a tenant, by hand (CONSOLE-MOVE-RUNBOOK, ConsoleMove): run from a shell on the console,
# in its web container, at the steps docs/runbooks/move-console-to-tenant.md names.
#
# The move's files, written by the console's own generator into a checkout of main (ROOT), with the DNS record's import
# ID read from the source's state (RECORD_ID, <zone id>/<record id>):
#   bin/rails 'tenants:move_files[console,platform]' ROOT=/tmp/move RECORD_ID=<zone id>/<record id>
# Its records moved to the target tenant, once the target's state holds it and the source's forgot it, and its tidy
# change proposed:
#   bin/rails 'tenants:move_records[console,platform]'
namespace :tenants do
  desc "Write the console's own move's files into a checkout of main (ROOT=<checkout> RECORD_ID=<zone id>/<record id>)"
  task :move_files, %i[name target] => :environment do |_, args|
    move = ConsoleMove.new(name: args[:name], target: args[:target])
    move.write_files!(root: ENV.fetch("ROOT", Rails.root.join("..").to_s), record_id: ENV.fetch("RECORD_ID", "")).each do |result, path|
      puts "#{result.to_s.humanize} #{path}"
    end
  rescue ConsoleMove::Refused => e
    abort "Refused: #{e.message}"
  end

  desc "Move the console's own VM's records to its new tenant after its move by hand, and propose its tidy change"
  task :move_records, %i[name target] => :environment do |_, args|
    tidy = ConsoleMove.new(name: args[:name], target: args[:target]).record!
    puts "#{tidy.instance_name}'s instance, services, backup policy and history, service checks and sizes are tenant #{Tenants::Roots.label(tidy.root)}'s."
    puts "Change ##{tidy.id} deletes import_#{tidy.instance_name}.tf and removed_#{tidy.instance_name}.tf: its plans run once the worker is back."
  rescue ConsoleMove::Refused => e
    abort "Refused: #{e.message}"
  end
end
