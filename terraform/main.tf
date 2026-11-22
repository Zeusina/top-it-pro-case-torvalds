module "mgmt" { # Сеть для зоны MGMT через модуль
  source = "./modules/network"

  name = "mgmt"
  cidr = "10.32.0.0/24"
}

module "dmz" { # Сеть для зоны DMZ через модуль
  source = "./modules/network"
  name   = "dmz"
  cidr   = "10.32.1.0/24"
}

data "openstack_networking_secgroup_v2" "default" {
  name = "default"
}

resource "selectel_vpc_public_port_v1" "router_wan" { # Создаем внешний ip напрямую, так как он один
  project_id  = local.cloud.auth.project_id
  region      = local.cloud.region_name
  description = "Wan port for router"

  security_group_ids = [
    data.openstack_networking_secgroup_v2.default.id
  ]
}

data "openstack_compute_flavor_v2" "shared_server" { # Shared сервер с 2 ядра и 2гб и 20% гарантированного использования CPU
  name = "PRC20.2-2048"
}

data "openstack_compute_flavor_v2" "shared_router" { # Shared сервер с 4 ядра и 8гб и 20% гарантированного использования CPU - конфигурация для маршрутизатора
  name = "PRC20.4-8192"
}

module "app_1" {
  source     = "./modules/server"
  name       = "app-1"
  image_name = "Ubuntu 26.04 LTS 64-bit"
  zone       = "ru-3b"
  networks = {
    dmz = {
      network_id = module.dmz.network_id
      subnet_id  = module.dmz.subnet_id
    }
  }
  flavor_id = data.openstack_compute_flavor_v2.shared_server.id
}

module "app_2" {
  source     = "./modules/server"
  name       = "app-2"
  image_name = "Ubuntu 26.04 LTS 64-bit"
  zone       = "ru-3b"
  networks = {
    dmz = {
      network_id = module.dmz.network_id
      subnet_id  = module.dmz.subnet_id
    }
  }
  flavor_id = data.openstack_compute_flavor_v2.shared_server.id
}

module "bastion" {
  source     = "./modules/server"
  name       = "bastion"
  image_name = "Ubuntu 26.04 LTS 64-bit"
  zone       = "ru-3b"
  networks = {
    mgmt = {
      network_id = module.mgmt.network_id
      subnet_id  = module.mgmt.subnet_id
    }
  }
  flavor_id = data.openstack_compute_flavor_v2.shared_server.id
}

module "router" {
  source     = "./modules/server"
  name       = "router"
  image_name = "Ubuntu 26.04 LTS 64-bit" # TODO: Поменять образ на UserGate NGFW
  zone       = "ru-3b"

  default_gateway_ip = selectel_vpc_public_port_v1.router_wan.ip_address

  networks = {
    mgmt = {
      network_id = module.mgmt.network_id
      subnet_id  = module.mgmt.subnet_id
      allowed_ips = [
        module.mgmt.subnet_cidr
      ]
      fixed_ip = module.mgmt.subnet_gateway_ip
    }
    dmz = {
      network_id = module.dmz.network_id
      subnet_id  = module.dmz.subnet_id
      allowed_ips = [
        module.dmz.subnet_cidr
      ]
      fixed_ip = module.dmz.subnet_gateway_ip
    }
    wan = {
      type       = "existing"
      port_id    = selectel_vpc_public_port_v1.router_wan.id
      network_id = selectel_vpc_public_port_v1.router_wan.network_id
    }
  }
  flavor_id = data.openstack_compute_flavor_v2.shared_router.id
}