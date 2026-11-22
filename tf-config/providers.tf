# Until P0-APP-CONFIG-OUT (#54) moves it to the Shadetree repository, this root holds only
# Shadetree's SES and email config. VMs live in projects/<project>/ (ADR 0010).

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}

provider "aws" {
  region = var.aws_region
}
