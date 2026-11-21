resource "openstack_compute_flavor_v2" "this" { # Flavor
  name      = "${var.name}-flavor"
  vcpus     = var.vcpus
  ram       = var.ram
  disk      = var.disk
  is_public = false
}

data "openstack_images_image_v2" "this" { # Image
  name        = var.image_name
  most_recent = true
  visibility  = "public"
}

resource "openstack_networking_port_v2" "this" { # Port
  name           = "${var.name}-port"
  network_id     = var.network_id
  admin_state_up = true

  fixed_ip {
    subnet_id  = var.subnet_id
    ip_address = var.ip_address
  }
}

resource "openstack_compute_instance_v2" "this" { # Server
  name              = var.name
  flavor_id         = openstack_compute_flavor_v2.this.id
  key_pair          = var.key_pair
  availability_zone = var.zone

  network {
    port = openstack_networking_port_v2.this.id
  }

  block_device {
    uuid                  = data.openstack_images_image_v2.this.id
    source_type           = "image"
    destination_type      = "local"
    boot_index            = 0
    delete_on_termination = true
  }
}
