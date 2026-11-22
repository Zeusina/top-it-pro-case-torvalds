variable "name" {
  type = string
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
  default = null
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

variable "flavor_id" {
  type = string
  description = "Server flavour Id"
}

variable "tags" { # Делаем сервер прерываемым
  type = list(string)
  default = [ "preemptible" ]
}

variable "disk_size" { # Для shared серверов нужен сетевой диск
  type = number
  default = 20
  description = "Size of server's network drive"
}
