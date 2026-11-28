networks = {
  mgmt = { cidr = "10.32.0.0/24" }
  dmz  = { cidr = "10.32.1.0/24" }
}

wan = {
  description    = "Wan port for router"
  security_group = "default"
}
vms = {
  app1 = {
    image_name = "Ubuntu 26.04 LTS 64-bit"
    zone       = "ru-3b"
    flavor     = "PRC20.2-2048"
    networks   = { dmz = {} }
  }
  app2 = {
    image_name = "Ubuntu 26.04 LTS 64-bit"
    zone       = "ru-3b"
    flavor     = "PRC20.2-2048"
    networks   = { dmz = {} }
  }
  bastion = {
    image_name = "Ubuntu 26.04 LTS 64-bit"
    zone       = "ru-3b"
    flavor     = "PRC20.2-2048"
    networks   = { mgmt = {} }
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
