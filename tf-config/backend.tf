terraform {
  backend "gcs" {
    bucket  = "tf-state-hostilecity"
    prefix  = "terraform/state"
  }

  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.0"
    }
  }
}