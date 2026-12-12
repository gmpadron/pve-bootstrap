# Variables de este servidor. Sus valores están en pve-bootstrap.auto.tfvars, que
# pve-bootstrap.sh rehace al guardar el servidor. Este archivo es tuyo: añade las tuyas.

variable "node_name" {
  description = "Nodo de este servidor"
  type        = string
}

variable "nodes" {
  description = "Todos los nodos del cluster (este servidor y los que se le unan)"
  type        = list(string)
}

variable "pve_ip" {
  description = "IP del host Proxmox"
  type        = string
}

variable "prefix" {
  description = "Máscara de red corta (24 = 255.255.255.0)"
  type        = number
}

variable "lan_gateway" {
  type = string
}

variable "dns_server" {
  type = string
}

variable "admin_user" {
  type = string
}

variable "ssh_public_key" {
  description = "Tu clave pública SSH (la misma que lleva la ISO)"
  type        = string
}

variable "datastore" {
  description = "Almacenamiento de los discos de las VMs"
  type        = string
}

variable "bridge" {
  description = "Bridge de red de las VMs"
  type        = string
}
