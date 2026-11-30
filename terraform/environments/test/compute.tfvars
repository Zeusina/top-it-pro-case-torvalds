vms = {
  app1 = {
    image_name = "Ubuntu 26.04 LTS 64-bit"
    zone       = "ru-3b"
    flavor     = "PRC20.2-2048"
    networks   = { dmz = { fixed_ip = "10.10.20.11" } }
  }
  app2 = {
    image_name = "Ubuntu 26.04 LTS 64-bit"
    zone       = "ru-3b"
    flavor     = "PRC20.2-2048"
    networks   = { dmz = { fixed_ip = "10.10.20.12" } }
  }
  bastion = {
    image_name = "Ubuntu 26.04 LTS 64-bit"
    zone       = "ru-3b"
    flavor     = "PRC20.2-2048"
    networks   = { mgmt = { fixed_ip = "10.10.30.10" } }
  }
  monitoring = {
    image_name = "Ubuntu 26.04 LTS 64-bit"
    zone       = "ru-3b"
    flavor     = "PRC20.2-2048"
    networks   = { mgmt = { fixed_ip = "10.10.30.11" } }
  }
  ugw = {
    image_name       = "ngfw-sys"
    image_visibility = "shared"
    zone             = "ru-3b"
    flavor           = "PRC20.4-8192"
    wan              = true
    networks = {
      mgmt = { gateway = true }
      dmz  = { gateway = true }
    }
  }
}
