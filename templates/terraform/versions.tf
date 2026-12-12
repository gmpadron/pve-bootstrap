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

  # El token NO va aquí: Terraform lo lee de PROXMOX_VE_API_TOKEN. Desde esta carpeta:
  #   export PROXMOX_VE_API_TOKEN="$(cat ../../../infra/secrets/data/@@SRV_ID@@/proxmox_token)"
  # o desde tu gestor de contraseñas (mira infra/README.md → Terraform)

  ssh {
    agent    = true
    username = "root"
  }
}
