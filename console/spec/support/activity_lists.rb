# Activity's lists say of a change what its own page does (ACTIVITY-CHANGES). The change pages' specs call this for every
# state they show, so a status a list would get wrong, a filter would miss, or the bell would leave out, fails there.
module ActivityLists
  def expect_lists_to_agree(change)
    page = ChangePage.new(ChangeRequest.find(change.id))
    expect(ChangePage.for([ ChangeRequest.find(change.id) ]).first.status).to eq(page.status)
    expect(ChangePage::GROUPS.keys.select { ChangePage.in_group(_1).exists?(change.id) }).to eq([ page.group ])
  end

  # The bell on the page just shown has the change once while it needs the owner, and not otherwise (owner, 2026-12-22): as
  # itself, or as its tenant that waits for its interface.
  def expect_the_bell_to_agree(change)
    items = Nokogiri::HTML(response.body).css("a.bell-item").pluck("href")
    needed = %w[needs_you needs_attention].include?(ChangePage.new(ChangeRequest.find(change.id)).group)
    ways = [ change_request_path(change), (tenant_path(change.tenant_key, anchor: "assign") if needed && change.tenant_key) ]
    expect(items.count { ways.include?(_1) }).to eq(needed ? 1 : 0)
  end
end

RSpec.configure { |config| config.include ActivityLists }
