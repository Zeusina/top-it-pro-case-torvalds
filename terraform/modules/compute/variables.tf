variable "name" {
  type = string
}

variable "image_name" {
  type = string
}

variable "image_visibility" {
  type    = string
  default = "public"

  validation {
    condition     = contains(["public", "private", "community", "shared"], var.image_visibility)
    error_message = "Image visibility must be public, private, community, or shared."
  }
}

variable "zone" {
  type = string
}

variable "key_pair" {
  type        = string
  description = "Имя существующей SSH-ключевой пары"
  default     = null
}

variable "ip_address" {
  type        = string
  default     = null
  description = "Фиксированный IP в подсети. Если null, адрес выберется автоматически"
}

variable "flavor_id" {
  type        = string
  description = "Server flavour Id"
}

variable "tags" { # Делаем сервер прерываемым
  type    = list(string)
  default = ["preemptible"]
}

variable "disk_size" { # Для shared серверов нужен сетевой диск
  type        = number
  default     = 20
  description = "Size of server's network drive"
}

variable "default_gateway_ip" {
  description = "IP of the interface used for the default route"
  type        = string
  default     = null
}

variable "user_data" {
  description = "Cloud-init user_data content for the VM"
  type        = string
  default     = null
  sensitive   = true
}

variable "config_drive" {
  description = "Enable OpenStack config drive (required for UserGate cloud-init)"
  type        = bool
  default     = true
}

variable "networks" {
  type = map(object({
    # Ожидаем либо port id либо network, subnet id
    type       = optional(string, "managed")
    port_id    = optional(string)
    network_id = optional(string)
    subnet_id  = optional(string)
    fixed_ip   = optional(string)

    port_security_enabled = optional(bool)
    allowed_ips           = optional(list(string), [])
    security_group_ids    = optional(list(string))
  }))

  validation {
    condition = alltrue([
      for _, net in var.networks :
      contains(["existing", "managed"], net.type)
    ])
    error_message = "Specify network type existing/managed"
  }
}
