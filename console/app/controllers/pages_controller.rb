# Overview (FR-S.6). The other areas have their own controllers; Backups is no area of its own: backups are part of the
# PostgreSQL service tab (owner, 2026-12-17).
class PagesController < ApplicationController
  RECENT = 5

  # Overview (OVERVIEW-V2, FR-1.4; mockup overview-v2.html), of every tenant: what needs the owner and his network
  # (OverviewHelper, from what the bell reads), the host's room and the newest changes.
  #
  # A new console's is its setup steps, until the first instance runs (FIRST-RUN; mockup first-run.html).
  def overview
    return render(:first_run) unless helpers.first_run.over?

    @recent = ChangePage.for(ChangeRequest.order(created_at: :desc, id: :desc).limit(RECENT).to_a)
    @capacity = Capacity.new
  end
end
