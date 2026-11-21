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
