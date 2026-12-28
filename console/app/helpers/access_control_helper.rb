# Cloudflare Access's tab and dialogs (CLOUDFLARE-ACCESS-SERVICE; mockups services-v3-cf-access*.html).
module AccessControlHelper
  # A hostname's row (NEW-LOOK): [its tile's colour, its status's kind, the status].
  ROWS = { pending: [ :blu, :wait, "Pending" ], drifted: [ :amb, :warn, "Changed outside the console" ] }.freeze

  def access_row(row) = ROWS.fetch(row.state, [ :grn, :ok, "Protected" ])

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

  def access_tab_path(instance, **query) = instance_path(instance, tab: AccessControl::SERVICE, **query)
end
