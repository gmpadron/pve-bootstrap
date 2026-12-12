# Servidor @@SRV_ID@@ (@@TIPO_TXT@@)

Generado por `pve-bootstrap.sh` el @@GEN_DATE@@. Todos los valores están en `VARIABLES.md`.

@@SERVICIOS_MD@@

## Cómo se instala

1. `pve-bootstrap.sh` → **Servidores → Crear ISOs**: descarga la ISO oficial de Proxmox,
   mete dentro `answer.toml` y `first-boot.sh` de esta carpeta (y tus certificados, si lleva nginx) y te
   deja `privado/@@SRV_ID@@/proxmox-auto-*.iso`.
2. Graba la ISO en un USB (balenaEtcher), arranca el servidor desde él y elige
   **Automated Installation**. ⚠️ Borra el disco entero: **@@DISK_TXT@@**.
3. Espera unos **20-30 minutos**. Al terminar de instalar, el primer arranque
   @@FIRSTBOOT_TXT@@
4. `pve-bootstrap.sh` → **Mi PC → Traer datos**: copia `/root/INSTALACION-DATOS.md`
   (contraseñas y estado) a `privado/@@SRV_ID@@/datos/` y lo borra del servidor.
@@PASO5@@

## Archivos

| Archivo | Qué es |
|---|---|
| `answer.toml` | Respuestas del instalador de Proxmox |
| `first-boot.sh` | Lo que se ejecuta una vez al terminar de instalar. Léelo antes de crear la ISO |
| `elegir-disco.sh` | Elige el disco (max/min) y la tarjeta con cable al instalar |
| `pve-bootstrap.env` | Copia de la configuración de este servidor |

> Si vuelves a guardar este servidor se regenera esta carpeta (tus cambios a mano se pierden).

## Comprobaciones antes de instalar

- Tus backups se pueden restaurar (la instalación borra el disco).
- El rango DHCP del router no incluye @@IPS_TXT@@.
- El disco (**@@DISK_TXT@@**) y la MAC (`@@MAC@@`) son los del servidor (`lsblk`, `ip link`).
  Con `max`/`min` el disco se elige solo al instalar, sin contar USB; se ve en pantalla 5 segundos antes de borrar.
- Otros discos: **@@EXTRA_DISKS@@** (`all` = se borran y se añaden como `datos1`, `datos2`…; vacío = no se tocan).
  Con `all`, el servidor muestra en pantalla qué discos va a borrar durante 15 segundos.
