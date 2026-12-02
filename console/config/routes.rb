Rails.application.routes.draw do
  # Health check for the load balancer and deploys (NFR-3 extends it in P1-DEPLOY).
  get "up" => "rails/health#show", as: :rails_health_check

  root "pages#overview"
  get "instances" => "pages#instances"
  get "images" => "pages#images"
  get "services" => "pages#services"
  get "backups" => "pages#backups"
  get "activity" => "pages#activity"
end
