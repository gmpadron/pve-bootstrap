# Terraform

La VM de Defguard (@@DEFGUARD_VMID@@) y el CT de nginx (@@NGINX_VMID@@) los crea la ISO en el
primer arranque, así que **Terraform no los gestiona**: no los toques desde aquí.

Esta carpeta es para lo que añadas a partir de ahora. Para empezar:

```bash
cp ejemplo-vm.tf.example ejemplo-vm.tf     # una VM de prueba
export PROXMOX_VE_API_TOKEN="$(cat ../privado/datos/proxmox_token)"
ssh-add                                    # tu clave SSH, la usa el provider
terraform init
terraform plan
terraform apply
```

Para borrarla: `terraform destroy`.
