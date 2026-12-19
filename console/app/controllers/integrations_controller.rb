# Settings → Integrations (P1-INTEGRATIONS, FR-S.5; mockup integrations.html). The web app saves what an operator
# types, sealing the credential to the worker (CredentialBox), and never sends a credential back: the form shows only
# its age. Saving needs a recent second factor and is audited with the secret by name only. Each save, and the Test
# button, starts a connection test on the worker (Runs::IntegrationCheckJob).
class IntegrationsController < ApplicationController
  require_second_factor "change_integration", only: :update, unless: :github_app?
  # The GitHub App's key reaches every account the app is installed on: a code typed for this save (RUNNER-REGISTRATION-SCOPE).
  require_second_factor "change_integration", fresh: true, only: :update, if: :github_app?

  before_action :set_integration, except: :index
  before_action -> { response.headers["Cache-Control"] = "no-store" }, only: %i[edit update]

  def index
    @integrations = Integration.all_providers
  end

  def edit; end

  def update
    form = params[:integration].is_a?(ActionController::Parameters) ? params[:integration] : ActionController::Parameters.new
    changed = Integration.transaction do # the save and its test together, so no older test can speak for the new values
      @integration.change!(settings: form[:settings], secret: form[:secret], actor: Current.operator).tap { start_check! }
    end
    redirect_to edit_integration_path(@integration),
                notice: changed ? "Saved #{@integration.label}. Testing it now." : "Nothing changed. Testing #{@integration.label} again."
  rescue Integrations::Invalid => e
    @errors = e.errors # change! refused before assigning anything
    typed = form[:settings]
    @typed = typed.is_a?(ActionController::Parameters) ? typed.to_unsafe_h.select { |_, value| value.is_a?(String) } : {}
    render :edit, status: :unprocessable_content
  end

  def test
    return redirect_to(edit_integration_path(@integration), alert: "Save #{@integration.label}'s settings and credential first.") unless @integration.set_up?
    # One test at a time: repeated presses would queue runs, and repeated wrong sign-ins can lock an account (R73-9).
    return redirect_to(edit_integration_path(@integration), notice: "A test of #{@integration.label} is already running.") if @integration.status == :checking

    start_check!
    redirect_to edit_integration_path(@integration), notice: "Testing #{@integration.label}."
  end

  private

  def github_app? = params[:id] == Integrations::GithubApp::KEY

  def set_integration
    @integration = Integration.for(params[:id])
  end

  def start_check!
    Integration.transaction do
      run = Runs.start!(job_type: "integration_check", parameters: { integration: @integration.provider }, actor: Current.operator)
      @integration.save! if @integration.new_record?
      @integration.update!(last_check_run: run)
    end
  end
end
