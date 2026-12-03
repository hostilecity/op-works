# The audit log (FR-S.4, P1-AUDIT; mockup audit.html): read-only, behind sign-in like every page. Filters and the page
# position are query parameters (AuditLog), so any view can be bookmarked. There is no create, update or destroy
# action, and nothing here writes.
class AuditEventsController < ApplicationController
  def index
    # Read from the query string itself: Rails reserves params[:action] for the routed action ("index"), and the filter
    # is called action, as in Audit::Actions. Only plain strings are filter values.
    query = request.query_parameters.slice(*AuditLog::PARAMS.map(&:to_s)).select { |_, value| value.is_a?(String) }
    # The filter form sends every field; the address keeps only the ones in use, so it stays short when bookmarked.
    return redirect_to(helpers.audit_log_query_path(query)) if query.any? { |_, value| value.blank? }

    @log = AuditLog.new(query.with_indifferent_access)
    @page = @log.page
    @operators = Operator.where(id: @page.events.filter_map { |event| event.actor_id unless event.system? }.uniq).index_by(&:id)
    render status: (@log.valid? ? :ok : :unprocessable_content)
  end
end
