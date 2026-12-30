# Cloudflare Access's tab and dialogs (CLOUDFLARE-ACCESS-SERVICE; mockups services-v3-cf-access*.html).
module AccessControlHelper
  # A hostname's row (NEW-LOOK): [its tile's colour, its status's kind, the status, which a drifted one's differences say].
  ROWS = { pending: [ :blu, :wait, "Pending" ], drifted: [ :amb, :warn ], missing: [ :amb, :warn, "Not in place" ] }.freeze

  def access_row(row)
    color, kind, words = ROWS.fetch(row.state, [ :grn, :ok, "Protected" ])
    [ color, kind, words || differences_state(row.drift) ]
  end

  # The sessions a policy offers, the default first.
  def access_session_options(selected)
    sessions = AccessControl::SESSIONS.to_a.partition { _1.first == Generated::AccessControlFile::DEFAULT_SESSION }.flatten(1)
    options_for_select(sessions.map(&:reverse), selected || Generated::AccessControlFile::DEFAULT_SESSION)
  end

  # The lists a policy can pick: those with an address, each with its count.
  def access_list_options(selected)
    lists = AccessAllowList.includes(:members).order(:name).select { _1.members.any? }
    options_for_select(lists.map { [ "#{_1.name} · #{pluralize(_1.members.size, 'address')}", _1.name ] }, selected)
  end

  # How a change on the tab stands, in words.
  def access_change_words(change)
    "Change ##{change.id}, #{{ 'proposing' => 'being checked', 'waiting_for_approval' => 'waiting for approval', 'applying' => 'under way' }.fetch(change.state, change.state.humanize(capitalize: false))}"
  end

  # What else can be done about a change that is on main and stopped.
  def access_way_out(change)
    instance = Instance.current.find_by(tenant: change.root, name: AccessControl.owner(change.target_path).last) if change.access_to_take_over?
    tag.p(safe_join([ "Or change it on ", link_to("#{instance.name}'s Access Control tab", access_tab_path(instance)), "." ]), class: "chg-small", id: "access_way_out") if instance
  end

  def access_tab_path(instance, **query) = instance_path(instance, tab: AccessControl::SERVICE, **query)
end
