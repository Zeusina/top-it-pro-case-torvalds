locals {
  ssh_public_keys = [
    for name in sort(tolist(fileset("${path.root}/../keys", "*.pub"))) :
    trimspace(file("${path.root}/../keys/${name}"))
  ]
  ugw_init = merge(var.ugw_init, {
    wan_ip      = data.terraform_remote_state.public_ip.outputs.router_wan.ip_address
    wan_prefix  = split("/", data.terraform_remote_state.public_ip.outputs.router_wan.subnet)[1]
    wan_gateway = data.terraform_remote_state.public_ip.outputs.router_wan.gateway
  })
}

module "network" {
  for_each = var.networks
  source   = "./modules/network"

  name = each.key
  cidr = each.value.cidr
}

data "terraform_remote_state" "public_ip" {
  backend   = "s3"
  workspace = terraform.workspace
  config = {
    bucket                      = "torvalds-teraform-state"
    key                         = "case/public-ip/terraform.tfstate"
    region                      = "ru-3"
    endpoints                   = { s3 = "https://s3.ru-3.storage.selcloud.ru" }
    skip_region_validation      = true
    skip_credentials_validation = true
    skip_requesting_account_id  = true
    skip_s3_checksum            = true
    skip_metadata_api_check     = true
  }
}

data "openstack_compute_flavor_v2" "vm" {
  for_each = var.vms
  name     = each.value.flavor
}

module "compute" {
  for_each = { for name, vm in var.vms : name => vm if name != "ugw" }
  source   = "./modules/compute"

  wait_for = [for b in terraform_data.ugw_bootstrap : b.id]

  name               = each.key
  image_name         = each.value.image_name
  image_visibility   = each.value.image_visibility
  zone               = each.value.zone
  flavor_id          = data.openstack_compute_flavor_v2.vm[each.key].id
  default_gateway_ip = each.value.wan ? data.terraform_remote_state.public_ip.outputs.router_wan.ip_address : null
  network_order      = each.value.network_order
  user_data = each.value.user_data_template == null ? each.value.user_data : templatefile(
    each.value.user_data_template.path,
    merge(
      each.value.user_data_template.vars,
      { ssh_public_keys = local.ssh_public_keys },
      each.key == "monitoring" ? { domain = var.domain, monitoring_ip = var.monitoring_ip, grafana_admin_password_b64 = base64encode(var.grafana_admin_password), ugw_ip = module.network["mgmt"].subnet_gateway_ip, snmp_auth_password = var.ugw_snmp_auth_password, snmp_priv_password = var.ugw_snmp_priv_password } : {},
      each.key == "app1" ? { dash_username = var.dash_username, dash_password_b64 = base64encode(var.dash_password) } : {},
      each.value.user_data_template.app_ips != null ? { app_ips = each.value.user_data_template.app_ips } : {},
      each.key == "ugw" ? local.ugw_init : {}
    )
  )

  networks = merge(
    {
      for name, network in each.value.networks : name => {
        network_id  = module.network[name].network_id
        subnet_id   = module.network[name].subnet_id
        allowed_ips = network.gateway ? ["0.0.0.0/0"] : []
        fixed_ip    = network.gateway ? module.network[name].subnet_gateway_ip : network.fixed_ip
        mac_address = network.mac_address
      }
    },
    each.value.wan ? {
      wan = {
        type       = "existing"
        port_id    = data.terraform_remote_state.public_ip.outputs.router_wan.id
        network_id = data.terraform_remote_state.public_ip.outputs.router_wan.network_id
      }
    } : {}
  )
}

moved {
  from = module.compute["ugw"]
  to   = module.ugw["ugw"]
}

module "ugw" {
  for_each = { for name, vm in var.vms : name => vm if name == "ugw" }
  source   = "./modules/compute"

  name               = each.key
  image_name         = each.value.image_name
  image_visibility   = each.value.image_visibility
  zone               = each.value.zone
  flavor_id          = data.openstack_compute_flavor_v2.vm[each.key].id
  default_gateway_ip = data.terraform_remote_state.public_ip.outputs.router_wan.ip_address
  network_order      = each.value.network_order
  user_data = each.value.user_data_template == null ? each.value.user_data : templatefile(
    each.value.user_data_template.path,
    merge(each.value.user_data_template.vars, { ssh_public_keys = local.ssh_public_keys }, local.ugw_init)
  )

  networks = merge(
    {
      for name, network in each.value.networks : name => {
        network_id  = module.network[name].network_id
        subnet_id   = module.network[name].subnet_id
        allowed_ips = network.gateway ? ["0.0.0.0/0"] : []
        fixed_ip    = network.gateway ? module.network[name].subnet_gateway_ip : network.fixed_ip
        mac_address = network.mac_address
      }
    },
    {
      wan = {
        type       = "existing"
        port_id    = data.terraform_remote_state.public_ip.outputs.router_wan.id
        network_id = data.terraform_remote_state.public_ip.outputs.router_wan.network_id
      }
    }
  )
}

resource "terraform_data" "ugw_bootstrap" {
  for_each = module.ugw

  triggers_replace = [
    each.value.server_id,
    data.terraform_remote_state.public_ip.outputs.router_wan.ip_address,
    filesha256("${path.root}/../scripts/ugw-bootstrap.py"),
    filesha256("${path.root}/../scripts/ugw-rules.json"),
    var.domain,
    fileexists("${path.root}/../certs/fullchain.pem") ? filesha256("${path.root}/../certs/fullchain.pem") : "",
    fileexists("${path.root}/../certs/privkey.pem"),
    var.vms["app1"].networks["dmz"].fixed_ip,
    var.vms["app2"].networks["dmz"].fixed_ip,
    var.vms["bastion"].networks["mgmt"].fixed_ip,
    var.vms["ugw"].networks["mgmt"].mac_address,
    var.vms["ugw"].networks["dmz"].mac_address,
    sha256(var.ugw_init.admin_password),
    sha256(jsonencode(var.admin_ips)),
    var.monitoring_ip,
    sha256(var.ugw_snmp_auth_password),
    sha256(var.ugw_snmp_priv_password),
  ]

  provisioner "local-exec" {
    command = "python3 ../scripts/ugw-bootstrap.py"
    environment = {
      UGW_HOST           = data.terraform_remote_state.public_ip.outputs.router_wan.ip_address
      UGW_PASSWORD       = var.ugw_init.admin_password
      APP1_IP            = var.vms["app1"].networks["dmz"].fixed_ip
      APP2_IP            = var.vms["app2"].networks["dmz"].fixed_ip
      BASTION_IP         = var.vms["bastion"].networks["mgmt"].fixed_ip
      UGW_MGMT_MAC       = var.vms["ugw"].networks["mgmt"].mac_address
      UGW_DMZ_MAC        = var.vms["ugw"].networks["dmz"].mac_address
      ADMIN_IPS          = jsonencode(var.admin_ips)
      MONITORING_IP      = var.monitoring_ip
      DOMAIN             = var.domain
      SNMP_AUTH_PASSWORD = var.ugw_snmp_auth_password
      SNMP_PRIV_PASSWORD = var.ugw_snmp_priv_password
    }
  }
}
