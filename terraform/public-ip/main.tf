terraform {
  required_version = ">= 1.10.0"

  backend "s3" {
    bucket = "torvalds-teraform-state"
    key    = "case/public-ip/terraform.tfstate"
    region = "ru-3"

    endpoints = {
      s3 = "https://s3.ru-3.storage.selcloud.ru"
    }

    skip_region_validation      = true
    skip_credentials_validation = true
    skip_requesting_account_id  = true
    skip_s3_checksum            = true
    skip_metadata_api_check     = true
    use_lockfile                = true
  }

  required_providers {
    selectel = {
      source  = "selectel/selectel"
      version = "~> 8.6.0"
    }
    openstack = {
      source  = "terraform-provider-openstack/openstack"
      version = "3.4.0"
    }
  }
}

locals {
  clouds_file = try([for p in ["../clouds.yml", pathexpand("~/.config/openstack/clouds.yml")] : p if fileexists(p)][0], null)
  cloud       = yamldecode(file(local.clouds_file)).clouds.selectel
}

provider "openstack" {
  cloud = "selectel"
}

provider "selectel" {
  domain_name = local.cloud.auth.user_domain_name
  username    = local.cloud.auth.username
  password    = local.cloud.auth.password
  auth_url    = local.cloud.auth.auth_url
  auth_region = local.cloud.region_name
}

variable "wan" {
  type = object({
    description    = string
    security_group = string
  })
}

data "openstack_networking_secgroup_v2" "default" {
  name = var.wan.security_group
}

resource "selectel_vpc_public_port_v1" "router_wan" {
  project_id         = local.cloud.auth.project_id
  region             = local.cloud.region_name
  description        = var.wan.description
  security_group_ids = [data.openstack_networking_secgroup_v2.default.id]

  lifecycle {
    prevent_destroy = true
  }
}

output "router_wan" {
  value = {
    id         = selectel_vpc_public_port_v1.router_wan.id
    network_id = selectel_vpc_public_port_v1.router_wan.network_id
    ip_address = selectel_vpc_public_port_v1.router_wan.ip_address
    subnet     = selectel_vpc_public_port_v1.router_wan.subnet
    gateway    = selectel_vpc_public_port_v1.router_wan.gateway
  }
}
