variable "name" {
  type = string
}

variable "vcpus" {
  type = number
}

variable "ram" {
  type        = number
  description = "RAM в МБ"
}

variable "disk" {
  type        = number
  description = "Размер локального диска в ГБ (больше 0)"
}

variable "image_name" {
  type = string
}

variable "zone" {
  type = string
}

variable "key_pair" {
  type        = string
  description = "Имя существующей SSH-ключевой пары"
}

variable "network_id" {
  type = string
}

variable "subnet_id" {
  type = string
}

variable "ip_address" {
  type        = string
  default     = null
  description = "Фиксированный IP в подсети. Если null, адрес выберется автоматически"
}
