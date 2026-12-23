# Settings → Service secrets (P4-INSTALL, FR-4.3, AC-4.3; ADR 0008): the values services' secret inputs name, such as a
# database password. Typed once, sealed to the worker at once (ServiceSecret), and never shown again: the page lists
# names, who set each and when, and which instances' services name it. Setting or removing one needs a second factor.
class ServiceSecretsController < ApplicationController
  require_second_factor "change_service_secret", only: :create, words: -> { "save the secret #{form[:name].to_s.first(63)}" }, button: "Save",
                        back: -> { service_secrets_path }, carry: [ service_secret: %i[name] ], secrets: [ { name: "service_secret[value]", label: "Value", area: false } ]
  require_second_factor "change_service_secret", only: :destroy, words: -> { "remove the secret #{params[:name]}" }, button: "Remove", back: -> { service_secrets_path }

  before_action -> { response.headers["Cache-Control"] = "no-store" }

  # ?remove=<name> asks before removing one (owner, 2026-12-22): the page with its dialog.
  def index
    load_page
    @removing = @secrets.find { _1.name == params[:remove] }
  end

  def create
    secret = ServiceSecret.put!(name: form[:name], value: form[:value], actor: Current.operator)
    redirect_to service_secrets_path, notice: "Saved #{secret.name}. It reaches Ansible on the worker only."
  rescue ActiveRecord::RecordInvalid => e
    @errors = e.record.errors
    @typed_name = form[:name].to_s.first(63)
    load_page
    render :index, status: :unprocessable_content
  end

  def destroy
    secret = ServiceSecret.find_by!(name: params[:name])
    secret.remove!(actor: Current.operator)
    redirect_to service_secrets_path, notice: "Removed #{secret.name}."
  end

  private

  def form = params[:service_secret].is_a?(ActionController::Parameters) ? params[:service_secret].permit(:name, :value) : {}

  def load_page
    @secrets = ServiceSecret.order(:name)
    @named = InstanceService.where.not(services: {}).each_with_object(Hash.new { |h, k| h[k] = [] }) do |row, named|
      row.secret_names.each { named[_1] << row.name }
    end
  end
end
