# Settings → Fleet agent (FR-1.5, ADR 0013; mockup fleet-agent.html): the agent version VMs created from now on install,
# and image builds record, with its history; proposing a new one opens a change like any other, approved on its page.
# Proposing needs a second factor, since it decides what every new VM installs.
class FleetAgentsController < ApplicationController
  require_second_factor "change_agent_version", only: :create

  def show
    @request = AgentVersionRequest.new
    load_page
  end

  def create
    @request = AgentVersionRequest.new(params.expect(agent_version_request: [ :version ]))
    change = @request.submit!(actor: Current.operator)
    return redirect_to(change_request_path(change), notice: "Proposed fleet agent #{@request.version}. The worker is opening the pull request and planning it.") if change

    load_page
    render :show, status: :unprocessable_content
  end

  private

  def load_page
    @current = ChangeRequest.current_agent_version
    @on_main = AgentVersionRequest.on_main
    @version = @request.current_version
    @history = ChangeRequest.agent_versions.limit(20)
    @pending = ChangeRequest.pending.find_by(target_path: Generated::AgentVersionFile::PATH)
  end
end
