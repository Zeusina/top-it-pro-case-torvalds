resource "openstack_compute_flavor_v2" "this" {
  name  = var.name
  vcpus = var.vcpus
  ram   = var.ram
  disk  = var.disk
}
