locals {
  ssh_public_keys = [
    for name in sort(tolist(fileset("${path.root}/../keys", "*.pub"))) :
    trimspace(file("${path.root}/../keys/${name}"))
  ]
}

module "network" {
  for_each = var.networks
  source   = "./modules/network"

  name = each.key
  cidr = each.value.cidr
}

data "openstack_networking_secgroup_v2" "default" {
  name = var.wan.security_group
}

resource "selectel_vpc_public_port_v1" "router_wan" {
  project_id  = local.cloud.auth.project_id
  region      = local.cloud.region_name
  description = var.wan.description

  security_group_ids = [data.openstack_networking_secgroup_v2.default.id]
}

data "openstack_compute_flavor_v2" "vm" {
  for_each = var.vms
  name     = each.value.flavor
}

module "compute" {
  for_each = var.vms
  source   = "./modules/compute"

  name               = each.key
  image_name         = each.value.image_name
  image_visibility   = each.value.image_visibility
  zone               = each.value.zone
  flavor_id          = data.openstack_compute_flavor_v2.vm[each.key].id
  default_gateway_ip = each.value.wan ? selectel_vpc_public_port_v1.router_wan.ip_address : null

  networks = merge(
    {
      for name, network in each.value.networks : name => {
        network_id  = module.network[name].network_id
        subnet_id   = module.network[name].subnet_id
        allowed_ips = network.gateway ? [module.network[name].subnet_cidr] : []
        fixed_ip    = network.gateway ? module.network[name].subnet_gateway_ip : network.fixed_ip
      }
    },
    each.value.wan ? {
      wan = {
        type       = "existing"
        port_id    = selectel_vpc_public_port_v1.router_wan.id
        network_id = selectel_vpc_public_port_v1.router_wan.network_id
      }
    } : {}
  )
}
