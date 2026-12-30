require "rails_helper"

# P1-ACCESS acceptance: every route except sign-in, the OAuth callback and /up redirects anonymous requests to
# sign-in (FR-S.3, ADR 0006). Ported from Fleet Security's route-enumeration spec.
RSpec.describe "Console access", type: :request do
  # Routes that must work signed out: the sign-in page, the OAuth callback and failure, and sign-out; /health, which shows
  # no names or secrets; and the deploy hooks' routes, which need their bearer token instead (spec/requests/deploys_spec.rb).
  PUBLIC = %w[sessions#new sessions#create sessions#failure sessions#destroy health#show deploys#pause deploys#resume deploys#status].freeze

  def console_routes
    Rails.application.routes.routes.filter_map do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      # Not console routes: Rails' own (/up, and the engine routes Rails adds in development).
      next if controller.nil? || controller.start_with?("rails/")

      verb = route.verb.presence&.split("|")&.first || "GET"
      # A value each segment's constraint accepts, so the request reaches the controller: 1, a catalog key, a secret name, or a request's id or step.
      path = route.path.spec.to_s.sub("(.:format)", "").gsub(/[:*](\w+)/) do
        requirement = route.requirements[Regexp.last_match(1).to_sym]
        requirement ? [ "1", *Integrations::Catalog.keys, "A_SECRET", "0a1b2c3d-0000-4000-8000-0a1b2c3d4e5f", "review" ].find { requirement.match?(_1) } : "1"
      end
      { name: "#{controller}##{action}", verb: verb.downcase.to_sym, path: }
    end
  end

  it "finds the console routes" do
    expect(console_routes.pluck(:name)).to include("pages#overview", "instances#index", "second_factors#show", "second_factors#enrol", *PUBLIC)
  end

  it "mounts only Action Cable outside the enumeration, and it refuses anyone not signed in" do
    mounted = Rails.application.routes.routes.select { |route| route.defaults[:controller].nil? }.map { |route| route.path.spec.to_s }
    expect(mounted).to eq([ "/cable" ]), "mounted outside the controller routes: #{mounted.join(', ')}"
    # spec/channels/application_cable/connection_spec.rb proves the refusal; here, that it is the connection in use.
    expect(ActionCable.server.config.connection_class.call).to eq(ApplicationCable::Connection)
  end

  it "answers /up signed out" do
    get "/up"
    expect(response).to have_http_status(:ok)
  end

  it "redirects anonymous requests for every non-public route to sign-in" do
    protected = console_routes.reject { |route| PUBLIC.include?(route[:name]) }
    expect(protected).not_to be_empty
    protected.each do |route|
      public_send(route[:verb], route[:path])
      expect(response).to redirect_to(sign_in_path), "#{route[:verb].upcase} #{route[:path]} (#{route[:name]}) is reachable signed out"
    end
  end

  it "redirects an operator removed from the allowlist on every non-public route" do
    allow_operator("operator@example.com")
    sign_in_with_google
    OperatorAllowlistEntry.disallow!("operator@example.com")
    console_routes.reject { |route| PUBLIC.include?(route[:name]) }.each do |route|
      public_send(route[:verb], route[:path])
      expect(response).to redirect_to(sign_in_path), "#{route[:name]} is reachable after removal from the allowlist"
    end
  end

  it "requires sign-in in every controller unless the action is explicitly public" do
    Rails.application.eager_load!
    (ApplicationController.descendants + [ ApplicationController ]).each do |controller|
      next if controller.abstract? || controller.name.nil? || controller.name.end_with?("ProbeController") # spec-only controllers

      controller.action_methods.each do |action|
        next if PUBLIC.include?("#{controller.controller_path}##{action}")

        callbacks = controller._process_action_callbacks.select { |cb| cb.kind == :before && cb.filter == :require_operator! }
        applies = callbacks.any? { |cb| cb.instance_variable_get(:@if).empty? && cb.instance_variable_get(:@unless).empty? }
        expect(applies).to be(true), "#{controller}##{action} does not require a signed-in operator"
      end
    end
  end

  it "has no sign-up, password, or operator-creation route, and no password column" do
    paths = Rails.application.routes.routes.map { |route| route.path.spec.to_s }
    expect(paths.grep(/sign_up|register|password|operators/)).to eq([])
    columns = ActiveRecord::Base.connection.tables.flat_map { |t| ActiveRecord::Base.connection.columns(t).map { |c| "#{t}.#{c.name}" } }
    expect(columns.grep(/passw/)).to eq([])
  end
end
