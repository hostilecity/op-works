terraform {
  backend "gcs" {
    bucket  = "tf-state-hostilecity"
    prefix  = "terraform/state"
  }
}