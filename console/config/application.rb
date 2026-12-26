require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
# require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
# require "action_mailbox/engine"
# require "action_text/engine"
require "action_view/railtie"
require "action_cable/engine"
# require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

require_relative "../lib/server_request_id"

module Console
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # A field with an error is marked by FieldErrorsHelper, with no box of Rails' around it.
    config.action_view.field_error_proc = ->(field, _) { field }

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks])

    # No Turbo Native navigation routes: the console is a browser app, and every route it has requires sign-in except
    # the few spec/requests/access_spec.rb lists (P1-ACCESS).
    config.turbo.draw_routes = false
    # Action Cable at /cable carries live run logs (P1-RUNS); ApplicationCable::Connection refuses anyone not signed in.
    config.action_cable.mount_path = "/cable"

    # Request ids are always the server's own (lib/server_request_id.rb): audit events and logs carry them.
    config.middleware.insert_before ActionDispatch::RequestId, ServerRequestId

    # Console settings that are not secrets (config/console.yml), read once at boot.
    config.x.console = config_for(:console)
    # The image families (ADR 0020): Debian 13, Ubuntu 26.04 LTS.
    config.x.image_families = config_for(:image_families)

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # Don't generate system test files.
    config.generators.system_tests = nil
  end
end
