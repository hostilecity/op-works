# Settings → Integrations (P1-INTEGRATIONS, FR-S.5; mockup integrations.html). The web app saves what an operator
# types, sealing the credential to the worker (CredentialBox), and never sends a credential back: the form shows only
# its age. Saving needs a recent second factor and is audited with the secret by name only. Each save, and the Test
# button, starts a connection test on the worker (Runs::IntegrationCheckJob).
class IntegrationsController < ApplicationController
  require_second_factor "change_integration", only: :update

  before_action :set_integration, except: :index
  before_action -> { response.headers["Cache-Control"] = "no-store" }, only: %i[edit update]

  def index
    @integrations = Integration.all_providers
  end

  def edit; end

  def update
    form = params.fetch(:integration, {})
    changed = @integration.change!(settings: form.fetch(:settings, {}), secret: form[:secret].to_s, actor: Current.operator)
    start_check!
    redirect_to edit_integration_path(@integration),
                notice: changed ? "Saved #{@integration.label}. Testing it now." : "Nothing changed. Testing #{@integration.label} again."
  rescue Integrations::Invalid => e
    @errors = e.errors # change! refused before assigning anything
    render :edit, status: :unprocessable_content
  end

  def test
    return redirect_to(edit_integration_path(@integration), alert: "Save #{@integration.label}'s settings and credential first.") unless @integration.set_up?

    start_check!
    redirect_to edit_integration_path(@integration), notice: "Testing #{@integration.label}."
  end

  private

  def set_integration
    @integration = Integration.for(params[:id])
  end

  def start_check!
    Integration.transaction do
      run = Runs.start!(job_type: "integration_check", parameters: { integration: @integration.provider }, actor: Current.operator)
      @integration.update!(last_check_run: run)
    end
  end
end
