# Infraestructura: Proxmox + Defguard desde una ISO

Generado por `pve-bootstrap.sh` el @@GEN_DATE@@. Todos los valores están en `VARIABLES.md`.

| Qué | Dónde | IP |
|---|---|---|
| Proxmox VE | host `@@NODE_NAME@@` | @@PVE_IP@@ |
| nginx (proxy reverso, 80/443) | CT @@NGINX_VMID@@ | @@NGINX_IP@@ |
| Defguard (Core, DB, Edge, Gateway) | VM @@DEFGUARD_VMID@@ | @@DEFGUARD_IP@@ |
| VPN WireGuard | UDP @@WG_PORT@@ | @@VPN_CIDR@@ |

## Cómo funciona

1. `pve-bootstrap.sh` → **Configurar**: crea esta carpeta con tus datos.
2. Copia tus certificados a `privado/certs/` (mira `privado/README.md`).
3. `pve-bootstrap.sh` → **Crear la ISO**: descarga la ISO oficial de Proxmox,
   mete dentro `server/answer.toml` y `server/first-boot.sh` (con tus
   certificados) y te deja `privado/iso/proxmox-auto-*.iso`.
4. Graba la ISO en un USB (balenaEtcher), arranca el servidor desde él y elige
   **Automated Installation**. ⚠️ Borra el disco entero: **@@DISK_TXT@@**.
5. Espera unos **20-30 minutos**. Al terminar de instalar, el primer arranque:
   actualiza Proxmox, crea tu usuario, el token de Terraform, la VM de Defguard
   y el CT de nginx, y lo deja todo funcionando.
6. `pve-bootstrap.sh` → **Traer datos del servidor**: copia
   `/root/INSTALACION-DATOS.md` (contraseñas, token y estado) a `privado/datos/`
   y lo borra del servidor.
7. A mano: router, DNS y el asistente de Defguard (te lo explica
   `INSTALACION-DATOS.md`).

`pve-bootstrap.sh` → **Preparar mi PC** instala Terraform, Ansible y tu clave
SSH para gestionar el servidor después.

## Carpetas

| Carpeta | Qué hay | ¿A git? |
|---|---|---|
| `server/` | Lo que va dentro de la ISO. Puedes leerlo y editarlo antes de crearla | Sí |
| `terraform/` | Para crear VMs nuevas (Defguard y nginx no se gestionan aquí) | Sí |
| `ansible/` | `update-certs.yml` (cambiar certificados) y `actualizar.yml` | Sí |
| `privado/` | Certificados, ISOs, contraseñas y datos del servidor | **No** |

> Si vuelves a ejecutar **Configurar**, se regeneran `server/`, `terraform/`
> y `ansible/` con los valores nuevos (tus cambios a mano se pierden).
> `privado/` no se toca nunca.

## Comprobaciones antes de instalar

- Tus backups se pueden restaurar (la instalación borra el disco).
- El rango DHCP del router no incluye @@PVE_IP@@, @@NGINX_IP@@ ni @@DEFGUARD_IP@@.
- El disco (**@@DISK_TXT@@**) y la MAC (`@@MAC@@`) son los del servidor (`lsblk`, `ip link`).
  Con `max`/`min` el disco se elige solo al instalar, sin contar USB; se ve en pantalla 5 segundos antes de borrar.
- Otros discos: **@@EXTRA_DISKS@@** (`all` = se borran y se añaden como `datos1`, `datos2`…; vacío = no se tocan).
  Con `all`, el servidor muestra en pantalla qué discos va a borrar durante 15 segundos.
