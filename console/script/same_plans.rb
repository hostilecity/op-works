# Whether two commits plan the same in every Terraform root (TENANT-RAILS, ADR 0026): network, host and each tenant's, with
# what is there now, by the plan's own fingerprint (Runs::TerraformPlan#exact_fingerprint), as an approval is compared.
#
# It runs in the console's worker, which has the credentials, and needs nothing of the change it checks: from a Mac, with
# A and B the whole ids of the commits before and after,
#
#   git show ${B}:console/script/same_plans.rb | ssh <user>@<the console> "docker exec -i \$(docker ps -qf label=service=console -f label=role=worker | head -1) bin/rails runner - $A $B"
#
# It only plans, without Terraform's lock, and writes nothing: no run, no state, nothing in the database. It shares the
# worker's memory, so it doesn't start beside a run, or shortly before the scheduled ones. It prints each root in one
# line, with addresses and never a value, ends with "Nothing changes" or with what does, and exits with 1 for anything
# but the first.
require "fugit"

class SamePlans
  include Runs::TerraformWork

  COMMIT = /\A\h{40}\z/
  # The scheduled runs that take the worker's memory (config/recurring.yml), how long before them this doesn't start, and
  # how long after them their runs are there to be seen.
  SCHEDULED = { "refresh_plans" => "the hourly plans start", "build_image" => "the weekly image build starts", "check_services" => "the daily service checks start",
                "check_sizes" => "the daily size checks start" }.freeze
  BEFORE, AFTER = 25.minutes, 5.minutes
  SHOWN = 10 # addresses, or lines of a plan that failed
  Now = Struct.new(:id) { def beat! = true }

  # What the tools print, kept for when one fails, with every secret masked.
  class Log
    def initialize = (@masker, @lines = RunLog::Masker.new({}), [])

    def add_secret(name, value) = @masker.add(name, value)
    def console(text) = out_lines(text.to_s.lines(chomp: true))
    def out_lines(lines) = @lines.concat(lines.map { mask(_1) }).then { @lines.shift(@lines.size - 200) if @lines.size > 200 }
    def mask(text) = @masker.call(text.to_s.scrub)
    def clear = @lines.clear
    def last = @lines.reject(&:blank?).last(SHOWN)
  end

  def initialize(before = nil, after = nil, *more, out: $stdout)
    @commits = { "before" => before.to_s.downcase, "after" => after.to_s.downcase }
    @more = more
    @out = out
  end

  # Whether nothing changes.
  def call
    return say("Usage: same_plans.rb <before> <after>, each a commit's whole id (40 characters)") && false unless @more.empty? && @commits.values.all? { COMMIT.match?(_1) }
    return say("Nothing was compared: both are the same commit.") && false if @commits.values.uniq.one?

    wait = busy and return say("Nothing was compared: #{wait}") && false

    @run, @run_log = Now.new("same-plans-#{Process.pid}"), Log.new
    secrets_for(@run).each { |name, value| @run_log.add_secret(name, value) }
    in_workspace(@run) { |workspace| compare(@commits.to_h { |side, commit| [ side, checkout(workspace.join(side), commit, side) ] }) }
  rescue Runs::Failure => e
    failed("Nothing was compared", e)
  end

  private

  # What the worker does now or is about to do, and when to try again; nil when it is free. The reads every few minutes are
  # small and don't count.
  def busy
    return "a deploy is going on. Try again once it is done." if DeployPause.paused?

    run = Run.where(state: %w[queued running]).where.not(job_type: Run::SCHEDULED_READS).order(:id).first
    return "run ##{run.id} (#{RunTitle::TYPES.dig(run.job_type, 0) || run.job_type}) is #{run.running? ? 'going on' : 'waiting to start'}. Try again once it is done." if run

    schedule = YAML.safe_load(Rails.root.join("config/recurring.yml").read).fetch("production").slice(*SCHEDULED.keys)
    name, starts = schedule.map { |key, job| [ key, Fugit.parse(job.fetch("schedule")).next_time(Time.current).to_t ] }.min_by(&:last)
    return if starts > BEFORE.from_now

    "#{SCHEDULED.fetch(name)} in #{minutes(starts)}, and this takes the same memory. Try again in #{minutes(starts + AFTER)}."
  end

  def minutes(time) = "#{(count = [ ((time - Time.current) / 60).ceil, 1 ].max)} #{'minute'.pluralize(count)}"

  # What each kind of root needs: any tenant's name stands for all of theirs.
  def roots_for(_run) = [ *Tenants::Roots::SYSTEM, "tenant" ]

  def command(log, **options) = Runs::Command.new(log, on_tick: -> { true }, **options)

  # A workspace of its own for each commit, so that neither plan finds the other's files.
  def checkout(workspace, commit, side)
    FileUtils.mkdir_p(workspace.join("home"))
    workspace.join("terraformrc").write("")
    clone(@run_log, workspace)
    repo = workspace.join("repo").to_s
    remote_git(@run_log, workspace, [ "git", "fetch", "--depth", "1", "origin", commit ], chdir: repo)
    git(@run_log).run(%w[git checkout --detach FETCH_HEAD], env: base_env(workspace), chdir: repo)
    say("#{side.capitalize}: #{rev_parse(@run_log, workspace, 'HEAD')}")
    workspace
  end

  def compare(workspaces)
    keys = workspaces.values.flat_map { roots_in(_1) }.uniq.sort_by { [ Tenants::Roots.system?(_1) ? 0 : 1, _1 ] }
    same = keys.count { |key| same?(key, *workspaces.values) }
    say(same == keys.size && keys.any? ? "Nothing changes: #{same} roots plan the same at both." : "NOT the same: #{keys.size - same} of #{keys.size} roots, above.")
    same == keys.size && keys.any?
  end

  # Every root's folder there. One with a name that no root has would be left out unseen, so it stops the comparison.
  def roots_in(workspace)
    named = workspace.join("repo").glob("tf-config/{projects,tenants}/*").select(&:directory?).index_with { root_key(workspace, _1) }
    odd = named.select { _2.nil? }.keys.map { _1.relative_path_from(workspace.join("repo")).to_s }
    raise Runs::Failure.new("refused", "#{odd.sort.to_sentence} #{odd.one? ? "isn't a root's folder" : "aren't roots' folders"} by name") if odd.any?

    named.values
  end

  def same?(key, before, after)
    was, is = [ before, after ].map { @run_log.clear && plan(key, _1) }
    return say("#{Tenants::Roots.label(key)}: NOT whole, so nothing says that it is the same") && false if [ was, is ].any? { _1.exact_fingerprint.nil? }
    return say("#{Tenants::Roots.label(key)}: the same#{already(was)}") if was.exact_fingerprint == is.exact_fingerprint

    say("#{Tenants::Roots.label(key)}: CHANGES", *listed("before", was), *listed("after", is)) && false
  rescue Runs::Failure => e
    failed("#{Tenants::Roots.label(key)}: NOT planned", e)
  end

  def plan(key, workspace)
    root = root_dir(workspace, key)
    refuse_bound_values!(workspace, root)
    terraform_plan(@run_log, workspace, root)
  end

  # What main hasn't applied, or was changed by hand, is in both plans.
  def already(plan)
    done = actions(plan)
    ", #{done.size} #{done.one? ? 'difference' : 'differences'} in both (#{done.first(3).join(', ')}#{', ...' if done.size > 3})" if done.any?
  end

  def listed(side, plan)
    done = actions(plan)
    return [ "  #{side}: no changes to a resource" ] if done.empty?

    counts = [ *plan.resource_actions.values.map { _1.join(" and ") }, *plan.moves.map { "move" }, *plan.output_changes.map { "output" } ].tally.map { |what, count| "#{count} #{what}" }
    [ "  #{side}: #{counts.join(', ')}", *done.first(SHOWN).map { "    #{_1}" }, *("    and #{done.size - SHOWN} more" if done.size > SHOWN) ]
  end

  def actions(plan)
    plan.resource_actions.map { |address, actions| "#{actions.join(' and ')} #{address}" } + plan.moves.map { |to, from| "move #{from} to #{to}" } + plan.output_changes.keys.map { "change the output #{_1}" }
  end

  def failed(what, error)
    say("#{what}: #{@run_log.mask(error.message)}", *@run_log.last.map { "  #{_1}" })
    false
  end

  # Returns true, for what comes after.
  def say(*lines) = lines.each { @out.puts(_1) }.then { @out.flush }.then { true }
end

exit(1) if defined?(Rails::Command::RunnerCommand) && !SamePlans.new(*ARGV).call
