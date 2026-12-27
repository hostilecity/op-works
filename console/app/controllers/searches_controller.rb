# The top bar's search (FIND-ANYTHING, FR-S.6; mockups search-*.html): show is a page of what was found, for a browser
# without script; found is the same list alone, which the box shows under it while typing (find_controller.js). Read-only.
class SearchesController < ApplicationController
  before_action { response.headers["Cache-Control"] = "no-store" }
  before_action { @finder = Finder.new(params[:q]) }

  def show; end

  def found = render(partial: "list", locals: { finder: @finder })
end
