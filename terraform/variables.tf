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
    image_name = string
    zone       = string
    flavor     = string
    wan        = optional(bool, false)
    networks = map(object({
      gateway = optional(bool, false)
    }))
  }))
}
