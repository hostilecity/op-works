# The lists' own Project select (PROJECT-PAGES): a project the console doesn't know would otherwise mean every project
# (review R76-10), so the list says so and shows every project instead.
module RefusesUnknownProject
  private

  def refuse_unknown_project(to)
    return if params[:project].blank? || helpers.project_filter

    redirect_to to, alert: "There is no project #{params[:project].to_s.first(64)}."
  end
end
