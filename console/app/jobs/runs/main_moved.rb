module Runs
  # An approved change once main has moved (FR-S.2; owner, 2026-12-26: "an identical plan no longer needs a second approval
  # when main has moved"). Main was planned again, as always, and the change goes on when all of this holds; whatever
  # differs, or can't be told, asks again:
  #
  # - **What the plan is made from** is the same on main as in the approved plan's commit, by git: each of the change's
  #   roots (its lock file, so the providers, included), the modules, the shared values, the volumes' script that cloud-init
  #   embeds, and the change's own files wherever they are. What a plan shows as "known after apply" can only be trusted so.
  #   Of the tenants file, which a tenant's root reads only for its own port group, that tenant's entry.
  # - **What Ansible does after it:** ansible/ is the same too, but for a kind that never runs any (NO_PLAYS). A tunnel's
  #   routes get their addresses from the instance files of the instances they point to, in any tenant (ansible/inventory.py),
  #   so every instance file is, for a rename and for a request or a rebuild with a tunnel. A rename also points tunnels at
  #   the instance, so every services file is.
  # - **The plan** is the approved one, its fingerprint as ever and everything else an apply acts on that it leaves out
  #   (TerraformPlan#exact_fingerprint, kept with the plan that was approved).
  #
  # The console's key, a power-off nobody was asked about and every refusal are looked at as before, on the new plan.
  module MainMoved
    READS = [ "tf-config/modules", "tf-config/shared.tfvars", Generated::PersonalKeysFile::PATH, "ansible/roles/volumes/files/opw-volume.sh" ].freeze
    PLAYS = "ansible".freeze
    NO_PLAYS = %w[rail_move access access_control access_list access_migrate tenant tidy revert retire put_back deploy_key ssh_key].freeze
    SERVICES = "tf-config/**/*.services.yml".freeze
    INSTANCES = %w[tf-config/projects/*/instance_*.tf tf-config/tenants/*/instance_*.tf].freeze
    # One entry of the tenants file, as Generated::TenantsFile writes it: a rail's, under its key (TenantRail), which starts
    # with its tenant's name. What isn't one stays in what is compared, so that it counts as a change and never as none.
    ENTRY = %r{^  "(?<tenant>[a-z][a-z0-9-]*)(?:/(?<posture>#{TenantRail::POSTURE}))?" = \{\n(?<fields>(?:    .*\n)*)  \}\n}
    # The tenant that an entry says it is of, whichever its key says.
    SAID = /^    tenant +=(?<tenant>.*)\n/

    private

    # Whether the approval still stands on main as it is now, said in the log either way. main: its commit.
    def still_approved?(change, plan, main, log, workspace)
      other = moved_inputs(change, main, log, workspace)
      if other.nil? then log.console("Main had moved since the approval, and what changed can't be told: the approved plan's commit isn't in main's last #{self.class::HISTORY} commits.")
      elsif other.any? then log.console("Main had moved since the approval, and #{other.first(3).to_sentence} changed.")
      elsif change.plan_exact_hash.nil? || plan.exact_fingerprint != change.plan_exact_hash || !plan.approved_as?(change.approved_plan_hash) then log.console("Main had moved since the approval, and its plan isn't the approved one.")
      else return true
      end
      false
    end

    # For the log and the activity record, once nothing else asks for a new approval.
    def goes_on_moved!(change, main, log)
      log.console("Main had moved since the approval, from #{change.approved_head_sha.first(7)} to #{main.first(7)}. Its new plan is the one that was approved, so the change goes on.")
      Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::CHANGE_SAME_PLAN, target: change, changes: { "commit" => [ change.approved_head_sha, main ], "plan_hash" => change.approved_plan_hash })
    end

    # The files the change rests on that main has changed since the approved plan's commit, which has the change's own; nil
    # when git can't compare the two.
    def moved_inputs(change, main, log, workspace)
      roots = change.planned_roots.map { Tenants::Roots.path(_1) }
      own = change.file_operations.map { |_, file| file.respond_to?(:path) ? file.path : file }
      watched = [ *roots, *READS, *own, Generated::TenantsFile::PATH, *key_files(change), *(PLAYS unless NO_PLAYS.include?(change.kind)), *(SERVICES if change.kind == "rename"), *(INSTANCES if routes_play?(change, workspace)) ].uniq
      out = workspace.join("moved")
      status = git(log).run([ "git", "diff", "--name-only", "--no-renames", "--no-ext-diff", "-z", change.approved_head_sha, main, "--", *watched.map { _1.include?("*") ? ":(glob)#{_1}" : ":(literal)#{_1}" } ],
                            env: base_env(workspace), chdir: workspace.join("repo").to_s, stdout_to: out.to_s, allow_failure: true)
      return unless status.zero?

      changed = out.read.split("\0")
      changed.delete(Generated::TenantsFile::PATH) if own.exclude?(Generated::TenantsFile::PATH) && same_tenants?(change, main, log, workspace)
      changed
    end

    # Its tenants' deploy keys, for a change that still gives its instance one. An instance's own is in its root.
    def key_files(change) = !change.gives_tenant_key? ? [] : change.planned_roots.grep(Tenants::Roots::NAME).map { Generated::DeployKeyFile.path_for(_1) }

    # Whether Ansible may write a tunnel's routes after the change. A services file that can't be read counts.
    def routes_play?(change, workspace)
      return change.kind == "rename" unless %w[request rebuild].include?(change.kind)

      file = workspace.join("repo", Generated::ServicesFile.path_for(change.root, change.instance_name))
      return false unless file.exist? || file.symlink?

      services = YAML.safe_load(file.read)
      !services.is_a?(Hash) || services.key?(ServiceCatalog::TUNNEL)
    rescue Psych::Exception, SystemCallError
      true
    end

    # Whether the tenants file says the same of each tenant whose root the change plans: only when all that such a root reads
    # of it is its own entries, one for each of its rails, and all else in the file but the other tenants' is the same.
    def same_tenants?(change, main, log, workspace)
      return false if change.planned_roots.any? { Tenants::Roots.system?(_1) }

      own = change.roots.map { Tenants::Roots.name_of(_1) }
      return false unless change.roots.all? { |root| reads_only_its_own?(workspace.join("repo", Tenants::Roots.path(root)), Tenants::Roots.name_of(root)) }

      before, now = [ change.approved_head_sha, main ].map { |commit| tenants_at(commit, log, workspace)&.then { entries_of(own, _1) } }
      before.present? && before == now
    end

    def reads_only_its_own?(root, name)
      text = root.glob("**/*.tf").select(&:file?).map(&:read).join("\n")
      text.scan(/var\.tenants\b(?:\["([^"]*)"\])?/).flatten.all? { _1 && TenantRail::KEY.match?(_1) && TenantRail.tenant_of(_1) == name }
    end

    def tenants_at(commit, log, workspace)
      out = workspace.join("tenants")
      status = git(log).run([ "git", "show", "#{commit}:#{Generated::TenantsFile::PATH}" ], env: base_env(workspace), chdir: workspace.join("repo").to_s, stdout_to: out.to_s, allow_failure: true)
      out.read if status.zero?
    end

    # The file without the other tenants' entries, its checksum and blank lines. Another's is one that says so by its key and,
    # where it says its tenant too, by that.
    def entries_of(own, text)
      text.gsub(ENTRY) { |entry| others_entry?(own, $~) ? "" : entry }.lines.reject { _1.strip.empty? || _1.start_with?("# checksum: ") }.join
    end

    def others_entry?(own, entry)
      said = entry[:fields].scan(SAID).flatten
      own.exclude?(entry[:tenant]) && (entry[:posture] ? said == [ " #{entry[:tenant].to_json}" ] : said.empty?)
    end
  end
end
