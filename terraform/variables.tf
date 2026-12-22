variable "networks" {
  type = map(object({
    cidr = string
  }))
}

variable "domain" {
  description = "Public DNS name for services."
  type        = string

  validation {
    condition     = length(var.domain) <= 253 && can(regex("^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?(\\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)+$", var.domain))
    error_message = "domain must be a DNS hostname."
  }
}

variable "dash_username" {
  type = string
  validation {
    condition     = can(regex("^[A-Za-z0-9._-]{1,64}$", var.dash_username))
    error_message = "dash_username must contain only letters, digits, dot, underscore or hyphen."
  }
}

variable "dash_password" {
  type      = string
  sensitive = true
  validation {
    condition     = length(var.dash_password) >= 16 && !strcontains(var.dash_password, "\n") && !strcontains(var.dash_password, "\r")
    error_message = "dash_password must be at least 16 characters and contain no newline."
  }
}

variable "grafana_admin_password" {
  description = "Initial Grafana admin password; stored in Terraform state and VM user data."
  type        = string
  sensitive   = true
  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{16,128}$", var.grafana_admin_password))
    error_message = "grafana_admin_password must be 16-128 letters, digits, underscores or hyphens."
  }
}

variable "ugw_snmp_auth_password" {
  type      = string
  sensitive = true
  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{16,64}$", var.ugw_snmp_auth_password))
    error_message = "ugw_snmp_auth_password must be 16-64 letters, digits, underscores or hyphens."
  }
}

variable "ugw_snmp_priv_password" {
  type      = string
  sensitive = true
  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{16,64}$", var.ugw_snmp_priv_password))
    error_message = "ugw_snmp_priv_password must be 16-64 letters, digits, underscores or hyphens."
  }
}

variable "ugw_init" {
  description = "UGW initialization values; they will be stored in Terraform state and instance user data."
  sensitive   = true
  type = object({
    admin_password     = string
    license_pin        = string
    license_reg_name   = string
    license_email      = string
    license_first_name = string
    license_last_name  = string
    license_company    = string
    license_country    = string
    license_region     = string
  })

  validation {
    condition = alltrue([
      for value in values(var.ugw_init) :
      trimspace(value) != "" && !strcontains(value, "\n") && !strcontains(value, "\r")
    ])
    error_message = "All ugw_init values must be non-empty single-line strings."
  }
}

variable "admin_ips" {
  description = "IPv4 addresses or CIDRs permitted to access administrative services."
  type        = list(string)
  sensitive   = true

  validation {
    condition = length(var.admin_ips) > 0 && alltrue([
      for ip in var.admin_ips : can(cidrnetmask(strcontains(ip, "/") ? ip : "${ip}/32"))
    ])
    error_message = "admin_ips must contain at least one valid IPv4 address or CIDR."
  }
}

variable "monitoring_ip" {
  description = "monitoring address in the management network."
  type        = string
  default     = "10.10.30.12"

  validation {
    condition     = can(cidrnetmask("${var.monitoring_ip}/32"))
    error_message = "monitoring_ip must be a valid IPv4 address."
  }
}

variable "vms" {
  type = map(object({
    image_name       = string
    image_visibility = optional(string, "public")
    zone             = string
    flavor           = string
    wan              = optional(bool, false)
    network_order    = optional(list(string))
    user_data        = optional(string)
    user_data_template = optional(object({
      path    = string
      vars    = optional(map(string), {})
      app_ips = optional(list(string))
    }))
    networks = map(object({
      gateway     = optional(bool, false)
      fixed_ip    = optional(string)
      mac_address = optional(string)
    }))
  }))

  validation {
    condition     = alltrue([for vm in values(var.vms) : vm.user_data == null || vm.user_data_template == null])
    error_message = "Specify either user_data or user_data_template, not both."
  }

  validation {
    condition = alltrue([
      for vm in values(var.vms) : try(vm.user_data_template.app_ips, null) == null ? true : (
        length(vm.user_data_template.app_ips) > 0 &&
        alltrue([for ip in vm.user_data_template.app_ips : can(cidrhost("${ip}/32", 0))])
      )
    ])
    error_message = "app_ips must be a non-empty list of IPv4 addresses when specified."
  }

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
