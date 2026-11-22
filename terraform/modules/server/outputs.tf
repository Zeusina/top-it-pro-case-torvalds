output "server_id" {
  value = openstack_compute_instance_v2.this.id
}

output "port_ids" {
  value = {
    for key, port in openstack_networking_port_v2.this :
    key => port.id
  }
}

output "private_ips" {
  value = {
    for key, port in openstack_networking_port_v2.this :
    key => port.all_fixed_ips[0]
  }
}
