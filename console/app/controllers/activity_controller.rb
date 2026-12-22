# Activity (ACTIVITY-CHANGES, FR-1.4; mockups activity-v2.html, activity-v2-other.html): changes first, one status each
# (ChangeList), then the runs that belong to none, or every run (RunList). Filters and the page are in the address, so
# every view can be bookmarked. Read-only.
class ActivityController < ApplicationController
  include RefusesUnknownTenant

  before_action -> { refuse_unknown_tenant(url_for(only_path: true)) }
  before_action :old_address, only: :changes

  def changes
    query = filters(ChangeList) or return
    @list = ChangeList.new(query)
    @other_today, @other_failed = RunList.today(tenant: @list.tenant)
  end

  def other
    query = filters(RunList) or return
    @list = RunList.new(query)
  end

  private

  # The filters in the address. The filter form sends every field; the address keeps only the ones in use, so it stays
  # short when bookmarked: nil when it redirects there.
  def filters(list)
    query = given(list)
    return query.with_indifferent_access unless query.any? { |_, value| value.blank? }

    redirect_to(helpers.filtered_path(url_for(only_path: true), query))
    nil
  end

  def given(list) = request.query_parameters.slice(*list::PARAMS.map(&:to_s)).select { |_, value| value.is_a?(String) }

  # Until ACTIVITY-CHANGES, /activity listed runs: an address with a job type or a run's state still opens those runs.
  def old_address
    query = given(RunList)
    return unless Runs.job_classes.key?(query["type"]) || Run::STATES.include?(query["state"])

    redirect_to helpers.filtered_path(other_activity_path, query.merge("show" => RunList::EVERY))
  end
end
