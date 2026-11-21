resource "openstack_networking_network_v2" "this" {
  name           = var.name
  admin_state_up = true
}

resource "openstack_networking_subnet_v2" "this" {
  name       = "${var.name}-subnet"
  network_id = openstack_networking_network_v2.this.id

  cidr = var.cidr

  ip_version = 4

  enable_dhcp = false

}