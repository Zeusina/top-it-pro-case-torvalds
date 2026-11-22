output "network_id" {
  value = openstack_networking_network_v2.this.id
}

output "subnet_id" {
  value = openstack_networking_subnet_v2.this.id
}

output "subnet_cidr" {
  value = openstack_networking_subnet_v2.this.cidr
}

output "subnet_gateway_ip" {
  value = openstack_networking_subnet_v2.this.gateway_ip
}