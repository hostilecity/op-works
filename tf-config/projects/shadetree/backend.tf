terraform {
  backend "gcs" {
    bucket = "tf-state-hostilecity"
    prefix = "projects/shadetree"
  }

  required_providers {
    vsphere = {
      source = "hashicorp/vsphere"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.0"
    }
  }
}
