# Each hostname's Access application, for tf-config/test-online/example: what shows there that a second apply leaves the first one's as it is.
output "application_ids" {
  value = { for hostname, application in cloudflare_zero_trust_access_application.host : hostname => application.id }
}
