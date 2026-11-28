networks = {
  mgmt = { cidr = "10.10.30.0/24" }
  dmz  = { cidr = "10.10.20.0/24" }
}

wan = {
  description    = "Wan port for router"
  security_group = "default"
}
