# The root of tf-config/test-online/example once Cloudflare Access was removed from its app: its access-control file is gone, and all else
# is out of sight here. Its state still has the module, which tests/removed.tftest.hcl then plans alone.
terraform {
  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.52"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

variable "cloudflare_account_id" {
  type = string
}

variable "access_otp_idp_id" {
  type = string
}

variable "access_allow_lists" {
  type      = map(list(string))
  sensitive = true
}
