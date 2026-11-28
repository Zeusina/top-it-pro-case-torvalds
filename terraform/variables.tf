variable "networks" {
  type = map(object({
    cidr = string
  }))
}

variable "wan" {
  type = object({
    description    = string
    security_group = string
  })
}

variable "vms" {
  type = map(object({
    image_name       = string
    image_visibility = optional(string, "public")
    zone             = string
    flavor           = string
    wan              = optional(bool, false)
    networks = map(object({
      gateway  = optional(bool, false)
      fixed_ip = optional(string)
    }))
  }))

  validation {
    condition = alltrue(flatten([
      for vm in values(var.vms) : [
        for network in values(vm.networks) :
        network.fixed_ip == null ? true : (
          !network.gateway && can(cidrhost("${network.fixed_ip}/32", 0))
        )
      ]
    ]))
    error_message = "fixed_ip must be a valid IPv4 address and cannot be combined with gateway = true."
  }
}
