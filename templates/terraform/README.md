# Terraform de @@SRV_ID@@

Gestiona el Proxmox de `@@SRV_ID@@` (@@PVE_IP@@) y, si es un cluster, todos sus nodos:
@@CLUSTER_NODES@@. El estado de Terraform de este servidor vive solo en esta carpeta, así
que un `apply` aquí nunca toca otro servidor independiente.

La VM de Defguard (@@DEFGUARD_VMID@@) y el CT de nginx (@@NGINX_VMID@@) los crea la ISO en el
primer arranque, así que **Terraform no los gestiona**: no los toques desde aquí.

Esta carpeta es para lo que añadas a partir de ahora. Para empezar:

```bash
cp ejemplo-vm.tf.example ejemplo-vm.tf     # una VM de prueba
export PROXMOX_VE_API_TOKEN="$(cat ../../privado/@@SRV_ID@@/datos/proxmox_token)"   # ver «El token»
ssh-add                                    # tu clave SSH, la usa el provider
terraform init
terraform plan
terraform apply
```

Para borrarla: `terraform destroy`.

## El token

Terraform solo necesita la variable `PROXMOX_VE_API_TOKEN` con el token completo
(`terraform@pve!tf=...`). No hace falta que esté en el proyecto; elige una:

- **Archivo:** `privado/@@SRV_ID@@/datos/proxmox_token` (lo crea **Mi PC → Traer datos**;
  está en `.gitignore`). Es el `cat` de arriba.
- **Tu gestor de contraseñas:** guárdalo allí y expórtalo antes de usar Terraform con
  la herramienta de línea de comandos de tu gestor, o pégalo a mano:
  `read -rs PROXMOX_VE_API_TOKEN && export PROXMOX_VE_API_TOKEN`.
  Así el token no queda en el disco.

La variable dura lo que dure la terminal: al abrir otra, vuelve a exportarla.

## En qué nodo va cada cosa

`var.node_name` es este servidor (`@@NODE_NAME@@`). En un cluster, pon en cada recurso el
nodo que quieras, por ejemplo `node_name = "pve02"`; la lista está en `var.nodes`.

> `versions.tf`, `variables.tf` y este README se regeneran al guardar el servidor;
> tus `.tf` no se tocan.
