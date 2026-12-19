data "openstack_images_image_v2" "this" { # Image
  name        = var.image_name
  most_recent = true
  visibility  = var.image_visibility
}

resource "openstack_blockstorage_volume_v3" "this" {
  name              = "${var.name}-boot"
  size              = var.disk_size
  image_id          = data.openstack_images_image_v2.this.id
  volume_type       = "basic.${var.zone}"
  availability_zone = var.zone

  enable_online_resize = true

  lifecycle {
    ignore_changes = [image_id]
  }
}

locals {
  managed_networks = {
    for name, net in var.networks :
    name => net
    if net.type == "managed"
  }
}

resource "openstack_networking_port_v2" "this" { # Создаем порты для тех сетей где не передан id порта
  for_each = local.managed_networks

  name        = "${var.name}-${each.key}"
  network_id  = each.value.network_id
  mac_address = each.value.mac_address

  port_security_enabled = each.value.port_security_enabled
  security_group_ids    = each.value.security_group_ids

  dynamic "fixed_ip" { # Если указан фиксированный ip, применяем его
    for_each = each.value.subnet_id != null ? [1] : []

    content {
      subnet_id  = each.value.subnet_id
      ip_address = each.value.fixed_ip

    }
  }
  dynamic "allowed_address_pairs" { # Применяем разрешенные ip для защиты порта, если указаны
    for_each = each.value.allowed_ips

    content {
      ip_address = allowed_address_pairs.value
    }
  }
}

resource "openstack_compute_instance_v2" "this" { # Server
  name              = var.name
  flavor_id         = var.flavor_id
  key_pair          = var.key_pair
  availability_zone = var.zone
  tags              = var.tags
  user_data         = var.user_data
  metadata = var.default_gateway_ip != null ? {
    x_sel_server_default_addr = jsonencode({
      ipv4 = var.default_gateway_ip
    })
  } : {}

  dynamic "network" { # Используем заданный порядок сетей или порядок имен по умолчанию
    for_each = var.network_order != null ? var.network_order : keys(var.networks)
    content {
      port = var.networks[network.value].port_id != null ? var.networks[network.value].port_id : (
        openstack_networking_port_v2.this[network.value].id
      )
      uuid = var.networks[network.value].network_id
      name = var.networks[network.value].type == "existing" ? "network" : null # Почему-то имя нужно передавать только на внешний ip
    }
  }

  lifecycle {
    precondition {
      condition = var.network_order == null ? true : (
        length(var.network_order) == length(var.networks) &&
        toset(var.network_order) == toset(keys(var.networks))
      )
      error_message = "network_order must contain every network exactly once."
    }

    precondition {
      condition     = alltrue([for id in var.wait_for : id != ""])
      error_message = "wait_for dependencies must be resolved before creating the instance."
    }
  }

  block_device {
    uuid                  = openstack_blockstorage_volume_v3.this.id
    source_type           = "volume"
    destination_type      = "volume"
    boot_index            = 0
    delete_on_termination = false
  }
}
