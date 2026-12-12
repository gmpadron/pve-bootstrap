terraform {
  required_version = ">= 1.5"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.111"
    }
  }
}

provider "proxmox" {
  endpoint = "https://${var.pve_ip}:8006/"
  insecure = true # certificado autofirmado de Proxmox

  # El token NO va aquí. Antes de usar Terraform (desde esta carpeta):
  #   export PROXMOX_VE_API_TOKEN="$(cat ../../privado/@@SRV_ID@@/datos/proxmox_token)"
  # o desde tu gestor de contraseñas (mira el README de esta carpeta)

  ssh {
    agent    = true
    username = "root"
  }
}
