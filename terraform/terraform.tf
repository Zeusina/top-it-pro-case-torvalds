terraform {
  required_version = ">= 1.5.0"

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
