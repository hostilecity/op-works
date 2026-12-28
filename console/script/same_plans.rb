# Whether two commits plan the same in every Terraform root (TENANT-RAILS, ADR 0026): network, host and each tenant's, with
# what is there now, by the plan's own fingerprint (Runs::TerraformPlan#exact_fingerprint), as an approval is compared.
#
# It runs in the console's worker, which has the credentials, and needs nothing of the change it checks: from a Mac,
#
#   ssh <user>@<the console> 'docker exec -i $(docker ps -qf label=role=worker | head -1) bin/rails runner - main pull/<number>/head' < console/script/same_plans.rb
#
# The first is before, the second after: main, a commit's whole id, or a pull request as above. It only plans, without
# Terraform's lock, and writes nothing: no run, no state, nothing in the database. It prints each root in one line, with
# addresses and never a value, ends with "Nothing changes" or with what does, and exits with 1 for anything but the first.
class SamePlans
  include Runs::TerraformWork

  REF = %r{\A(?:main|[0-9a-f]{40}|pull/[1-9]\d{0,6}/head)\z}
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

  def initialize(before = nil, after = nil, out: $stdout)
    @refs = { "before" => before.to_s, "after" => after.to_s }
    @out = out
  end

  # Whether nothing changes.
  def call
    return say("Usage: same_plans.rb <before> <after>, each main, a commit's whole id or pull/<number>/head") && false unless @refs.values.all? { REF.match?(_1) }

    @run, @run_log = Now.new("same-plans-#{Process.pid}"), Log.new
    secrets_for(@run).each { |name, value| @run_log.add_secret(name, value) }
    in_workspace(@run) { |workspace| compare(@refs.to_h { |side, ref| [ side, checkout(workspace.join(side), ref, side) ] }) }
  rescue Runs::Failure => e
    failed("Nothing was compared", e)
  end

  private

  # What each kind of root needs: any tenant's name stands for all of theirs.
  def roots_for(_run) = [ *Tenants::Roots::SYSTEM, "tenant" ]

  def command(log, **options) = Runs::Command.new(log, on_tick: -> { true }, **options)

  # A workspace of its own for each commit, so that neither plan finds the other's files.
  def checkout(workspace, ref, side)
    FileUtils.mkdir_p(workspace.join("home"))
    workspace.join("terraformrc").write("")
    clone(@run_log, workspace)
    unless ref == "main"
      repo = workspace.join("repo").to_s
      remote_git(@run_log, workspace, [ "git", "fetch", "--depth", "1", "origin", ref ], chdir: repo)
      git(@run_log).run(%w[git checkout --detach FETCH_HEAD], env: base_env(workspace), chdir: repo)
    end
    say("#{side.capitalize}: #{ref}, #{rev_parse(@run_log, workspace, 'HEAD').first(12)}")
    workspace
  end

  def compare(workspaces)
    keys = workspaces.values.flat_map { roots_in(_1) }.uniq.sort_by { [ Tenants::Roots.system?(_1) ? 0 : 1, _1 ] }
    same = keys.count { |key| same?(key, *workspaces.values) }
    say(same == keys.size && keys.any? ? "Nothing changes: #{same} roots plan the same at both." : "NOT the same: #{keys.size - same} of #{keys.size} roots, above.")
    same == keys.size && keys.any?
  end

  def roots_in(workspace) = workspace.join("repo").glob("tf-config/{projects,tenants}/*").select(&:directory?).filter_map { root_key(workspace, _1) }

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
    [ "  #{side}: #{done.empty? ? 'no changes to a resource' : ''}#{done.first(SHOWN).join(', ')}#{", and #{done.size - SHOWN} more" if done.size > SHOWN}" ]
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
