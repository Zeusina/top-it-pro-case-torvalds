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
    user_data_file   = optional(string)
    networks = map(object({
      gateway = optional(bool, false)
    }))
  }))
}

variable "ugw_admin_password" {
  description = "Initial password for UserGate NGFW Admin user (set via secrets.auto.tfvars or TF_VAR_ugw_admin_password)"
  type        = string
  sensitive   = true
}

variable "ugw_allow_wan_admin" {
  description = "Temporarily allow UserGate Web Console (8001) and SSH CLI from WAN"
  type        = bool
  default     = true
}
