vms = {
  app1 = {
    image_name = "Ubuntu 26.04 LTS 64-bit"
    zone       = "ru-3b"
    flavor     = "PRC20.2-2048"
    networks   = { dmz = { fixed_ip = "10.10.20.11" } }
    user_data_template = {
      path = "../cloud-init/app1.yaml.tftpl"
      vars = { hostname = "app1", monitoring_ip = "10.10.30.12" }
    }
  }
  app2 = {
    image_name = "Ubuntu 26.04 LTS 64-bit"
    zone       = "ru-3b"
    flavor     = "PRC20.2-2048"
    networks   = { dmz = { fixed_ip = "10.10.20.12" } }
    user_data_template = {
      path = "../cloud-init/app2.yaml.tftpl"
      vars = { hostname = "app2", monitoring_ip = "10.10.30.12" }
    }
  }
  bastion = {
    image_name = "Ubuntu 26.04 LTS 64-bit"
    zone       = "ru-3b"
    flavor     = "PRC20.2-2048"
    networks   = { mgmt = { fixed_ip = "10.10.30.11" } }
    user_data_template = {
      path    = "../cloud-init/bastion.yaml.tftpl"
      vars    = { hostname = "bastion" }
      app_ips = ["10.10.20.11", "10.10.20.12", "10.10.30.12"]
    }
  }
  monitoring = {
    image_name = "Ubuntu 26.04 LTS 64-bit"
    zone       = "ru-3b"
    flavor     = "PRC20.2-2048"
    networks   = { mgmt = { fixed_ip = "10.10.30.12" } }
    user_data_template = {
      path = "../cloud-init/monitoring.yaml.tftpl"
      vars = {
        hostname = "monitoring"
        app1_ip  = "10.10.20.11"
        app2_ip  = "10.10.20.12"
      }
    }
  }
  ugw = {
    image_name       = "ngfw-sys"
    image_visibility = "shared"
    zone             = "ru-3b"
    flavor           = "PRC20.4-8192"
    wan              = true
    network_order    = ["mgmt", "dmz", "wan"]
    user_data_template = {
      path = "../cloud-init/ugw.yaml.tftpl"
    }
    networks = {
      mgmt = { gateway = true, mac_address = "fa:16:3e:00:00:01" }
      dmz  = { gateway = true, mac_address = "fa:16:3e:00:00:02" }
    }
  }
}
