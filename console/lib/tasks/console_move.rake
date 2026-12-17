# The console's own move into a tenant, by hand (CONSOLE-MOVE-RUNBOOK, ConsoleMove): run from a shell on the console,
# in its web container, at the steps docs/runbooks/move-console-to-tenant.md names.
#
# The move's files, written by the console's own generator into a checkout of main (ROOT, required: the console's
# image has none), with the DNS record's import ID read from the source's state (RECORD_ID, <zone id>/<record id>):
#   bin/rails 'tenants:move_files[console,platform]' ROOT=/tmp/move RECORD_ID=<zone id>/<record id>
# Its records moved to the target tenant, once the target's state holds it and the source's forgot it, its access file
# recorded as the move wrote it, and its tidy change proposed, with runs paused. ACTOR: the operator's email for the
# audit log (the system when left out); MERGE_SHA: the hand pull request's merge commit, if you have it:
#   bin/rails 'tenants:move_records[console,platform]' ACTOR=<email> MERGE_SHA=<sha>
# The same, back, for a rollback after it:
#   bin/rails 'tenants:move_records_back[console,platform]' ACTOR=<email>
namespace :tenants do
  desc "Write the console's own move's files into a checkout of main (ROOT=<checkout> RECORD_ID=<zone id>/<record id>)"
  task :move_files, %i[name target] => :environment do |_, args|
    root = ENV["ROOT"].presence or raise ConsoleMove::Refused, "pass ROOT=<a checkout of main>: the console's image has none"
    move = ConsoleMove.new(name: args[:name], target: args[:target])
    move.write_files!(root:, record_id: ENV.fetch("RECORD_ID", "")).each do |result, path|
      puts "#{result.to_s.humanize} #{path}"
    end
  rescue ConsoleMove::Refused => e
    abort "Refused: #{e.message}"
  end

  desc "Move the console's own VM's records to its new tenant after its move by hand, and propose its tidy change (ACTOR=<email> MERGE_SHA=<sha>)"
  task :move_records, %i[name target] => :environment do |_, args|
    move = ConsoleMove.new(name: args[:name], target: args[:target])
    tidy = move.record!(actor: ConsoleMove.actor(ENV.fetch("ACTOR", nil)), merge_sha: ENV.fetch("MERGE_SHA", nil))
    puts "#{tidy.instance_name}'s instance, services, backup policy and history, service checks, sizes and PostgreSQL reads are tenant #{Tenants::Roots.label(tidy.root)}'s."
    puts "Change ##{tidy.id} deletes import_#{tidy.instance_name}.tf and removed_#{tidy.instance_name}.tf: its plans run once the worker is back."
  rescue ConsoleMove::Refused => e
    abort "Refused: #{e.message}"
  end

  desc "Move the console's own VM's records back to its old tenant, for a rollback of its move by hand (ACTOR=<email>)"
  task :move_records_back, %i[name target] => :environment do |_, args|
    move = ConsoleMove.new(name: args[:name], target: args[:target])
    vm = move.record_back!(actor: ConsoleMove.actor(ENV.fetch("ACTOR", nil)))
    puts "#{vm.name}'s instance, services, backup policy and history, service checks, sizes and PostgreSQL reads are #{vm.tenant_label}'s again."
  rescue ConsoleMove::Refused => e
    abort "Refused: #{e.message}"
  end
end
