output "server_id" {
  value = openstack_compute_instance_v2.this.id
}

output "port_id" {
  value = openstack_networking_port_v2.this.id
}

output "private_ip" {
  value = openstack_networking_port_v2.this.all_fixed_ips[0]
}
