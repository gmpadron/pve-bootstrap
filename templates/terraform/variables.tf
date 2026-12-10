variable "node_name" {
  type    = string
  default = "@@NODE_NAME@@"
}

variable "pve_ip" {
  type    = string
  default = "@@PVE_IP@@"
}

variable "prefix" {
  type    = number
  default = @@PREFIX@@
}

variable "lan_gateway" {
  type    = string
  default = "@@GATEWAY@@"
}

variable "dns_server" {
  type    = string
  default = "@@DNS@@"
}

variable "admin_user" {
  type    = string
  default = "@@ADMIN_USER@@"
}

variable "ssh_public_key" {
  description = "Tu clave pública SSH (la misma que lleva la ISO)"
  type        = string
  default     = "@@SSH_PUB_KEY@@"
}

variable "datastore" {
  type    = string
  default = "@@DATASTORE@@"
}

variable "bridge" {
  type    = string
  default = "@@BRIDGE@@"
}
