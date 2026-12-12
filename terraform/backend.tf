terraform {
  required_version = ">= 1.10.0"

  backend "s3" {
    bucket = "torvalds-teraform-state"
    key    = "case/terraform.tfstate"
    region = "ru-3"

    endpoints = {
      s3 = "https://s3.ru-3.storage.selcloud.ru"
    }

    skip_region_validation      = true
    skip_credentials_validation = true
    skip_requesting_account_id  = true
    skip_s3_checksum            = true
    skip_metadata_api_check     = true

    use_lockfile = true
  }
}