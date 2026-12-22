mock_provider "openstack" {}
mock_provider "selectel" {
  mock_resource "selectel_vpc_public_port_v1" {
    override_during = plan
    defaults = {
      ip_address = "192.0.2.2"
      subnet     = "192.0.2.0/24"
      gateway    = "192.0.2.1"
    }
  }
}

override_data {
  target = data.terraform_remote_state.public_ip
  values = {
    outputs = {
      router_wan = {
        id         = "public-port"
        network_id = "public-network"
        ip_address = "192.0.2.2"
        subnet     = "192.0.2.0/24"
        gateway    = "192.0.2.1"
      }
    }
  }
}

variables {
  domain                 = "example.com"
  grafana_admin_password = "test-grafana-password"
  ugw_snmp_auth_password = "test-auth-password"
  ugw_snmp_priv_password = "test-priv-password"
  dash_username          = "admin"
  dash_password          = "test-password-12345"
  admin_ips              = ["0.0.0.0/0"]
  ugw_init = {
    admin_password     = "test-password"
    license_pin        = "test-pin"
    license_reg_name   = "test"
    license_email      = "test@example.com"
    license_first_name = "test"
    license_last_name  = "test"
    license_company    = "test"
    license_country    = "test"
    license_region     = "test"
  }
}

run "cloud_init" {
  command = plan

  module {
    source = "./modules/compute"
  }

  variables {
    name       = "app"
    image_name = "Ubuntu"
    zone       = "ru-3b"
    flavor_id  = "flavor"
    networks   = {}
    user_data  = templatefile("../cloud-init/app1.yaml.tftpl", { hostname = "app", monitoring_ip = "10.10.30.12", ssh_public_keys = ["ssh-ed25519 example key"], dash_username = "admin", dash_password_b64 = base64encode("test-password-12345") })
  }

  assert {
    condition     = nonsensitive(startswith(openstack_compute_instance_v2.this.user_data, "#cloud-config\n") && yamldecode(openstack_compute_instance_v2.this.user_data).hostname == "app" && contains(yamldecode(openstack_compute_instance_v2.this.user_data).packages, "nginx"))
    error_message = "The rendered cloud-init must be passed to the instance."
  }

  assert {
    condition     = nonsensitive(yamldecode(openstack_compute_instance_v2.this.user_data).users[1].ssh_authorized_keys == ["ssh-ed25519 example key"])
    error_message = "The app1 cloud-init must contain the supplied SSH keys."
  }

  assert {
    condition = nonsensitive(
      strcontains(openstack_compute_instance_v2.this.user_data, "auth_basic \"Linux-dash\";") &&
      strcontains(openstack_compute_instance_v2.this.user_data, "location /dash/") &&
      strcontains(openstack_compute_instance_v2.this.user_data, "auth_basic_user_file /etc/nginx/.dash-htpasswd;")
    )
    error_message = "Linux-dash must require Basic Auth on its subpath."
  }

  assert {
    condition = nonsensitive(
      strcontains(openstack_compute_instance_v2.this.user_data, "listen 8082;") &&
      strcontains(openstack_compute_instance_v2.this.user_data, "location = / { return 301 https://$host/whoami$is_args$args; }") &&
      strcontains(openstack_compute_instance_v2.this.user_data, "location ^~ /__ugw_https_root/ { return 404; }") &&
      !strcontains(openstack_compute_instance_v2.this.user_data, "listen 8084;")
    )
    error_message = "The HTTPS fallback must redirect only the root and reject other paths."
  }
}

run "cloud_init_ssh_keys" {
  command = plan

  module {
    source = "./modules/compute"
  }

  variables {
    name       = "app2"
    image_name = "Ubuntu"
    zone       = "ru-3b"
    flavor_id  = "flavor"
    networks   = {}
    user_data = templatefile("../cloud-init/app2.yaml.tftpl", {
      hostname        = "app2"
      monitoring_ip   = "10.10.30.12"
      ssh_public_keys = ["ssh-ed25519 example key"]
    })
  }

  assert {
    condition     = nonsensitive(yamldecode(openstack_compute_instance_v2.this.user_data).users[0].ssh_authorized_keys == ["ssh-ed25519 example key"] && contains(yamldecode(openstack_compute_instance_v2.this.user_data).packages, "prometheus-node-exporter"))
    error_message = "The rendered app2 cloud-init must contain the supplied SSH keys and prometheus-node-exporter."
  }
}

run "monitoring_memory_settings" {
  command = plan

  module {
    source = "./modules/compute"
  }

  variables {
    name       = "monitoring"
    image_name = "Ubuntu"
    zone       = "ru-3b"
    flavor_id  = "flavor"
    networks   = {}
    user_data = templatefile("../cloud-init/monitoring.yaml.tftpl", {
      hostname                   = "monitoring"
      app1_ip                    = "10.10.20.11"
      app2_ip                    = "10.10.20.12"
      monitoring_ip              = "10.10.30.12"
      domain                     = "example.com"
      grafana_admin_password_b64 = base64encode("test-grafana-password")
      snmp_auth_password         = "test-auth-password"
      snmp_priv_password         = "test-priv-password"
      ugw_ip                     = "10.10.30.1"
      ssh_public_keys            = ["ssh-ed25519 example key"]
    })
  }

  assert {
    condition = nonsensitive(
      yamldecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/compose.yaml"])).services.grafana.mem_limit == "1g" &&
      contains(yamldecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/compose.yaml"])).services.grafana.ports, "10.10.30.12:3000:3000") &&
      contains(yamldecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/compose.yaml"])).services.grafana.environment, "GF_SERVER_ROOT_URL=https://example.com/grafana/") &&
      yamldecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/compose.yaml"])).services.grafana.memswap_limit == "1536m" &&
      yamldecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/compose.yaml"])).services.alloy.mem_limit == "512m" &&
      yamldecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/compose.yaml"])).services.alloy.memswap_limit == "768m" &&
      trimspace(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/etc/sysctl.d/99-monitoring.conf"])) == "vm.swappiness = 10" &&
      contains(yamldecode(openstack_compute_instance_v2.this.user_data).runcmd, "sysctl -p /etc/sysctl.d/99-monitoring.conf")
    )
    error_message = "Monitoring must configure the tested container memory and swappiness limits."
  }

  assert {
    condition = nonsensitive(
      anytrue([for command in yamldecode(openstack_compute_instance_v2.this.user_data).runcmd :
        strcontains(command, "https://grafana.com/api/dashboards/1860/revisions/latest/download") &&
        strcontains(command, "victoriametrics") &&
        strcontains(command, "node-exporter-full.json")
      ]) &&
      anytrue([for command in yamldecode(openstack_compute_instance_v2.this.user_data).runcmd :
        strcontains(command, base64encode("test-grafana-password")) &&
        strcontains(command, "if [ ! -f /opt/monitoring/.env ]")
      ]) &&
      anytrue([for file in yamldecode(openstack_compute_instance_v2.this.user_data).write_files :
        file.path == "/opt/monitoring/grafana/dashboards/lab-overview.json"
      ])
    )
    error_message = "Monitoring must provision both dashboards and initialize Grafana from the supplied password without overwriting an existing .env."
  }

  assert {
    condition = nonsensitive(
      yamldecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/snmp/snmp.yml"])).auths.ugw_v3.security_level == "authPriv" &&
      one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.owner if f.path == "/opt/monitoring/snmp/snmp.yml"]) == "root:root" &&
      one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.permissions if f.path == "/opt/monitoring/snmp/snmp.yml"]) == "0400" &&
      yamldecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/snmp/snmp.yml"])).auths.ugw_v3.password == "test-auth-password" &&
      length(yamldecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/snmp/snmp.yml"])).modules.usergate.metrics) == 3 &&
      one([for p in jsondecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/grafana/dashboards/lab-overview.json"])).panels : p.type if p.id == 8]) == "state-timeline" &&
      one([for p in jsondecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/grafana/dashboards/lab-overview.json"])).panels : p.targets[0].expr if p.id == 8]) == "up{job=\"ugw\"}" &&
      strcontains(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/grafana/dashboards/lab-overview.json"]), "usergate_cpu_percent") &&
      strcontains(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/grafana/dashboards/lab-overview.json"]), "/var/log/remote/10.10.30.1.log")
    )
    error_message = "UserGate SNMPv3 and log dashboard must be configured."
  }

  assert {
    condition = (
      strcontains(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/alloy/config.alloy"]), "loki.process \"remote_syslog\"") &&
      contains([for v in jsondecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/grafana/dashboards/lab-overview.json"])).templating.list : v.name], "level") &&
      contains([for v in jsondecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/grafana/dashboards/lab-overview.json"])).templating.list : v.name], "filename") &&
      contains([for v in jsondecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/grafana/dashboards/lab-overview.json"])).templating.list : v.name], "search") &&
      one([for v in jsondecode(one([for f in yamldecode(openstack_compute_instance_v2.this.user_data).write_files : f.content if f.path == "/opt/monitoring/grafana/dashboards/lab-overview.json"])).templating.list : v.query if v.name == "level"]) == "info,warn,error,fatal"
    )
    error_message = "Alloy log level processing and Grafana log filtering variables must be configured."
  }
}

run "reject_multiple_user_data_sources" {
  command = plan

  variables {
    vms = {
      app = {
        image_name = "Ubuntu"
        zone       = "ru-3b"
        flavor     = "flavor"
        networks   = {}
        user_data  = "#cloud-config"
        user_data_template = {
          path = "tests/cloud-init.tftpl"
          vars = { hostname = "app" }
        }
      }
    }
  }

  expect_failures = [var.vms]
}

run "test_environment" {
  command = plan

  assert {
    condition = strcontains(
      yamldecode(templatefile(var.vms.bastion.user_data_template.path, {
        hostname        = "bastion"
        ssh_public_keys = ["ssh-ed25519 example key"]
        app_ips         = var.vms.bastion.user_data_template.app_ips
      })).write_files[0].content,
      "PermitOpen 10.10.20.11:22 10.10.20.12:22 10.10.30.12:22"
    )
    error_message = "Bastion must allow SSH forwarding to the app DMZ and monitoring MGMT addresses."
  }

  assert {
    condition = (
      startswith(templatefile(var.vms.monitoring.user_data_template.path, merge(var.vms.monitoring.user_data_template.vars, { ssh_public_keys = ["ssh-ed25519 example key"], domain = var.domain, monitoring_ip = var.monitoring_ip, grafana_admin_password_b64 = base64encode("test-grafana-password"), snmp_auth_password = "test-auth-password", snmp_priv_password = "test-priv-password", ugw_ip = "10.10.30.1" })), "#cloud-config\n") &&
      yamldecode(templatefile(var.vms.monitoring.user_data_template.path, merge(var.vms.monitoring.user_data_template.vars, { ssh_public_keys = ["ssh-ed25519 example key"], domain = var.domain, monitoring_ip = var.monitoring_ip, grafana_admin_password_b64 = base64encode("test-grafana-password"), snmp_auth_password = "test-auth-password", snmp_priv_password = "test-priv-password", ugw_ip = "10.10.30.1" }))).hostname == "monitoring" &&
      contains(yamldecode(templatefile(var.vms.monitoring.user_data_template.path, merge(var.vms.monitoring.user_data_template.vars, { ssh_public_keys = ["ssh-ed25519 example key"], domain = var.domain, monitoring_ip = var.monitoring_ip, grafana_admin_password_b64 = base64encode("test-grafana-password"), snmp_auth_password = "test-auth-password", snmp_priv_password = "test-priv-password", ugw_ip = "10.10.30.1" }))).packages, "docker-compose-v2") &&
      strcontains(templatefile(var.vms.monitoring.user_data_template.path, merge(var.vms.monitoring.user_data_template.vars, { ssh_public_keys = ["ssh-ed25519 example key"], domain = var.domain, monitoring_ip = var.monitoring_ip, grafana_admin_password_b64 = base64encode("test-grafana-password"), snmp_auth_password = "test-auth-password", snmp_priv_password = "test-priv-password", ugw_ip = "10.10.30.1" })), "10.10.20.11:9100") &&
      strcontains(templatefile(var.vms.monitoring.user_data_template.path, merge(var.vms.monitoring.user_data_template.vars, { ssh_public_keys = ["ssh-ed25519 example key"], domain = var.domain, monitoring_ip = var.monitoring_ip, grafana_admin_password_b64 = base64encode("test-grafana-password"), snmp_auth_password = "test-auth-password", snmp_priv_password = "test-priv-password", ugw_ip = "10.10.30.1" })), "10.10.20.12:9100")
    )
    error_message = "Monitoring cloud-init must render a valid monitoring stack with app1 and app2 scrape targets."
  }

  assert {
    condition = nonsensitive(
      strcontains(templatefile(var.vms.ugw.user_data_template.path, local.ugw_init), "password test-password") &&
      strcontains(templatefile(var.vms.ugw.user_data_template.path, local.ugw_init), "pin_code: test-pin") &&
      length(regexall("iface-mode dhcp", templatefile(var.vms.ugw.user_data_template.path, local.ugw_init))) == 2 &&
      strcontains(templatefile(var.vms.ugw.user_data_template.path, local.ugw_init), "name \"WAN\"") &&
      strcontains(templatefile(var.vms.ugw.user_data_template.path, local.ugw_init), "ip-addresses [ 192.0.2.2/24 ]") &&
      strcontains(templatefile(var.vms.ugw.user_data_template.path, local.ugw_init), "ip 192.0.2.1") &&
      length(regexall("zone \"Trusted\"", templatefile(var.vms.ugw.user_data_template.path, local.ugw_init))) == 4 &&
      strcontains(templatefile(var.vms.ugw.user_data_template.path, local.ugw_init), "enabled-services [ \"HTTPS RPC\" ]")
    )
    error_message = "UGW user data must render the supplied initialization values."
  }

  assert {
    condition     = keys(module.network) == ["dmz", "mgmt"]
    error_message = "Test networks do not match the expected configuration."
  }

  assert {
    condition     = keys(module.compute) == ["app1", "app2", "bastion", "monitoring"] && keys(module.ugw) == ["ugw"]
    error_message = "Test VMs do not match the expected configuration."
  }

  assert {
    condition = (
      var.vms.ugw.networks.mgmt.mac_address == "fa:16:3e:00:00:01" &&
      var.vms.ugw.networks.dmz.mac_address == "fa:16:3e:00:00:02"
    )
    error_message = "UGW private interfaces must use the configured MAC addresses."
  }

  assert {
    condition = (
      length(local.ssh_public_keys) == length(fileset("${path.root}/../keys", "*.pub")) &&
      alltrue([for name in fileset("${path.root}/../keys", "*.pub") :
        contains(local.ssh_public_keys, trimspace(file("${path.root}/../keys/${name}")))
      ])
    )
    error_message = "Public keys must be read from the keys directory."
  }
}

run "private_image" {
  command = plan

  module {
    source = "./modules/compute"
  }

  variables {
    name             = "ugw"
    image_name       = "ngfw-sys"
    image_visibility = "private"
    zone             = "ru-3b"
    flavor_id        = "flavor"
    networks         = {}
  }

  assert {
    condition     = data.openstack_images_image_v2.this.visibility == "private"
    error_message = "The compute module must look up the requested private image."
  }
}

run "static_ip" {
  command = plan

  module {
    source = "./modules/compute"
  }

  variables {
    name       = "app"
    image_name = "Ubuntu"
    zone       = "ru-3b"
    flavor_id  = "flavor"
    networks = {
      dmz = {
        network_id = "network"
        subnet_id  = "subnet"
        fixed_ip   = "10.32.1.10"
      }
    }
  }

  assert {
    condition     = openstack_networking_port_v2.this["dmz"].fixed_ip[0].ip_address == "10.32.1.10"
    error_message = "The requested static IP must be passed to the port."
  }
}

run "routed_source_addresses" {
  command = plan

  module {
    source = "./modules/compute"
  }

  variables {
    name       = "ugw"
    image_name = "ngfw"
    zone       = "ru-3b"
    flavor_id  = "flavor"
    networks = {
      dmz = {
        network_id  = "network"
        allowed_ips = ["0.0.0.0/0"]
      }
    }
  }

  assert {
    condition     = one(openstack_networking_port_v2.this["dmz"].allowed_address_pairs).ip_address == "0.0.0.0/0"
    error_message = "The gateway port must allow forwarded source addresses."
  }
}

run "reject_gateway_with_fixed_ip" {
  command = plan

  variables {
    vms = {
      app = {
        image_name = "Ubuntu"
        zone       = "ru-3b"
        flavor     = "flavor"
        networks   = { dmz = { gateway = true, fixed_ip = "10.32.1.10" } }
      }
    }
  }

  expect_failures = [var.vms]
}

run "network_order" {
  command = plan

  module {
    source = "./modules/compute"
  }

  variables {
    name          = "ugw"
    image_name    = "ngfw-sys"
    zone          = "ru-3b"
    flavor_id     = "flavor"
    network_order = ["mgmt", "dmz", "wan"]
    networks = {
      dmz  = { type = "existing", port_id = "dmz-port" }
      mgmt = { type = "existing", port_id = "mgmt-port" }
      wan  = { type = "existing", port_id = "wan-port" }
    }
  }

  assert {
    condition     = [for network in openstack_compute_instance_v2.this.network : network.port] == ["mgmt-port", "dmz-port", "wan-port"]
    error_message = "UGW interfaces must be attached in MGMT, DMZ, WAN order."
  }
}
