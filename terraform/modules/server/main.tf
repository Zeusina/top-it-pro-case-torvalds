data "openstack_images_image_v2" "this" { # Image
  name        = var.image_name
  most_recent = true
  visibility  = "public"
}

resource "openstack_blockstorage_volume_v3" "this" {
  name = "${var.name}-boot"
  size = var.disk_size
  image_id = data.openstack_images_image_v2.this.id
  volume_type = "basic.${var.zone}"
  availability_zone = var.zone

  enable_online_resize = true

  lifecycle {
    ignore_changes = [ image_id ]
  }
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
  flavor_id         = var.flavor_id
  key_pair          = var.key_pair
  availability_zone = var.zone
  tags = var.tags

  network {
    port = openstack_networking_port_v2.this.id
  }

  block_device {
    uuid = openstack_blockstorage_volume_v3.this.id
    source_type = "volume"
    destination_type = "volume"
    boot_index = 0
    delete_on_termination = false
  }
}
