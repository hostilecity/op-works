# Where and how come from the console's OPNsense integration, on the worker only (ADR 0003, ADR 0012): the address as
# -var, the key and secret as TF_VAR_*, and its certificate checked first. By hand, tf-config/bin/tf reads them from the
# ignored terraform.tfvars.
provider "opnsense" {
  uri            = var.opnsense_url
  api_key        = var.opnsense_api_key
  api_secret     = var.opnsense_api_secret
  allow_insecure = false
}
