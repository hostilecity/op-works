# Activity's lists say of a change what its own page does (ACTIVITY-CHANGES). The change pages' specs call this for every
# state they show, so a status a list would get wrong, or a filter would miss, fails there.
module ActivityLists
  def expect_lists_to_agree(change)
    page = ChangePage.new(ChangeRequest.find(change.id))
    expect(ChangePage.for([ ChangeRequest.find(change.id) ]).first.status).to eq(page.status)
    expect(ChangePage::GROUPS.keys.select { ChangePage.in_group(_1).exists?(change.id) }).to eq([ page.group ])
  end
end

RSpec.configure { |config| config.include ActivityLists }
