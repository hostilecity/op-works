# An app put online with its sign-in in the same root (ONLINE-ONE-CHANGE): one tunnel file and one access-control file, as the console
# writes them, in a root of its own so Infra CI checks with terraform test that the worker's order works: the sign-in's module alone
# (-target), then the whole root, which has only the tunnel's part left. A console spec keeps both files equal to the
# generators' output. Tested with stand-in providers only: no backend, no provider settings, no credential.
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

output "sign_in" {
  value = module.access_control_web.application_ids["shop.example.org"]
}

output "record" {
  value = cloudflare_record.route_shop_example_org.id
}
