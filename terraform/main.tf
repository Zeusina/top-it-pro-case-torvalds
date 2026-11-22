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


resource "openstack_networking_secgroup_v2" "router_wan" {
  name                 = "router-wan"
  description          = "Allow all, filter on router"
  delete_default_rules = true
}

resource "openstack_networking_secgroup_rule_v2" "allow_ingress" { # Правило для входящего трафика
  security_group_id = openstack_networking_secgroup_v2.router_wan.id
  direction         = "ingress"
  ethertype         = "IPv4"
  remote_ip_prefix  = "0.0.0.0/0"
}

resource "openstack_networking_secgroup_rule_v2" "allow_egress" { # Правило для исходящего трафика
  security_group_id = openstack_networking_secgroup_v2.router_wan.id
  direction         = "egress"
  ethertype         = "IPv4"
  remote_ip_prefix  = "0.0.0.0/0"
}

resource "selectel_vpc_public_port_v1" "router_wan" { # Создаем внешний ip напрямую, так как он один
  project_id  = local.cloud.auth.project_id
  region      = local.cloud.region_name
  description = "Router WAN"

  security_group_ids = [
    openstack_networking_secgroup_v2.router_wan.id
  ]
}

module "router_flavor" {
  source = "./modules/flavor"
  name = "router-flavor"
  vcpus = 4
  ram = 8192
}

data "openstack_compute_flavor_v2" "shared" { # Shared сервер с 2 ядра и 2гб и 20% гарантированного использования CPU
  name = "PRC20.2-2048"
}

module "app_1" {
  source = "./modules/server"
  name = "app-1"
  image_name = "Ubuntu 26.04 LTS 64-bit"
  zone = "ru-3b"
  network_id = module.dmz.network_id
  subnet_id = module.dmz.subnet_id
  flavor_id = data.openstack_compute_flavor_v2.shared.id
}

module "app_2" {
  source = "./modules/server"
  name = "app-2"
  image_name = "Ubuntu 26.04 LTS 64-bit"
  zone = "ru-3b"
  network_id = module.dmz.network_id
  subnet_id = module.dmz.subnet_id
  flavor_id = data.openstack_compute_flavor_v2.shared.id
}