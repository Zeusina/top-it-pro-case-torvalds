variable "name" {
  type = string
}

variable "vcpus" {
  type    = number
  default = 2
}

variable "ram" {
  type        = number
  description = "RAM in Mb"
}

variable "disk" {
  type        = number
  description = "Local disk size in GB, 0 = network drive"
  default     = 0
}