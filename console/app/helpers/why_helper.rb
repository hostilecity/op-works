# Why a run failed, as its pages say it (FAILURE-WHY; Runs::Why): the one next step with its link, the tool's own line, and the log
# opened where it says so.
module WhyHelper
  # The next step in a sentence. again: what the page's own button is called there.
  def why_next(why, again: "try again")
    step = why.next_step(again:) or return
    path = why_path(why) if step.link
    safe_join([ step.before, path ? link_to(step.link, path, class: "text-primary") : step.link, step.after ].compact_blank)
  end

  # Where the cause is put right, or nil when the console has no page for it any more.
  def why_path(why)
    case why.kind
    when "blocked" then why_allow_path(why)
    when "disk" then why_instance(why)&.then { disks_tab_path(_1) }
    when "refused" then edit_integration_path(why.integration) if Integrations::Catalog::BY_KEY.key?(why.integration)
    end
  end

  # Where what an instance can't reach is allowed: its tenant's outbound rules. The one place that says so (SERVICE-REACH's list
  # for the service, once it is there: why.host, why.role, why.instance).
  def why_allow_path(why) = Tenant.current.find_by(key: why.run.root)&.then { tenant_access_url(_1, drawer: "outbound") }

  # The tool's own line, small, or that it is hidden, or nothing.
  def why_said(why, tag_name = :p)
    return tag.public_send(tag_name, "Its output is hidden, as it could hold a password.", class: "said") if why.hidden?

    why.quote&.then { |quote| tag.public_send(tag_name, safe_join([ tag.span(why.tool), " ", tag.code(quote) ]), class: "said") }
  end

  # A run's page, open at the line that says why it failed, when one does.
  def run_log_path(run) = (line = run.why&.line) ? run_path(run, line:, anchor: "log_line_#{line}") : run_path(run)

  private

  def why_instance(why) = Instance.current.find_by(tenant: why.run.root, name: why.instance)
end
