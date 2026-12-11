<div align="center">

<h1>pve-bootstrap</h1>

<h3>Instalación de Proxmox VE preparada para Terraform y Ansible</h3>

<p>Genera una ISO de instalación automática que deja el servidor con acceso VPN (WireGuard),<br>proxy reverso con TLS y API configurada para desplegar servicios como código.</p>

<p><img alt="Proxmox VE 9" src="https://img.shields.io/badge/Proxmox_VE-9-E57000?style=flat-square&logo=proxmox&logoColor=white"> <img alt="WireGuard" src="https://img.shields.io/badge/WireGuard-Defguard-88171A?style=flat-square&logo=wireguard&logoColor=white"> <img alt="nginx" src="https://img.shields.io/badge/nginx-TLS-009639?style=flat-square&logo=nginx&logoColor=white"> <img alt="Terraform" src="https://img.shields.io/badge/Terraform-7B42BC?style=flat-square&logo=terraform&logoColor=white"> <img alt="Ansible" src="https://img.shields.io/badge/Ansible-EE0000?style=flat-square&logo=ansible&logoColor=white"> <img alt="MIT" src="https://img.shields.io/badge/licencia-MIT-blue?style=flat-square"></p>

<p><sub>Linux · macOS · Windows (Git Bash / WSL)</sub></p>

<p><a href="#uso-rápido"><b>Uso</b></a> &nbsp;·&nbsp; <a href="#sin-preguntas-archivo-de-configuración"><b>Configuración</b></a> &nbsp;·&nbsp; <a href="#qué-pasa-en-el-servidor"><b>Proceso de instalación</b></a> &nbsp;·&nbsp; <a href="#seguridad"><b>Seguridad</b></a></p>

</div>

<br>

---

## Características

| | |
|---|---|
| **Asistente interactivo** | Interfaz de terminal con menús y validación de cada dato |
| **Modo sin preguntas** | Un archivo `.env` y un comando. Repetible y versionable |
| **Una sola ISO** | Descarga Proxmox VE, la verifica y añade la instalación y configuración completas |
| **Seguro por defecto** | SSH solo con clave, panel de la VPN solo en red interna, contraseñas generadas en el servidor |
| **Listo para IaC** | Token de Terraform y playbooks de Ansible preparados para desplegar servicios |
| **Documentado** | Al terminar genera un informe con accesos, estado de cada paso y tareas pendientes |

```text
pve-bootstrap.sh  ──►  ISO automática  ──►  Proxmox VE instalado
                                            ├── VM  Defguard (VPN WireGuard)
                                            ├── CT  nginx (proxy reverso + TLS)
                                            └── usuario, token de Terraform, SSH solo con clave
```

> **Aviso:** la instalación borra el disco que indiques. Úsalo en un servidor
> dedicado y comprueba tus backups antes.

## Requisitos

| Dónde | Qué |
|---|---|
| Tu ordenador | Linux, macOS o Windows (Git Bash / WSL), `bash`, `curl`, `ssh` |
| Para crear la ISO | **Docker** (Docker Desktop u OrbStack) o una máquina Debian/Proxmox |
| El servidor | x86_64, un disco que se pueda borrar, red por cable |
| Red | IPs fijas libres fuera del DHCP para el host, nginx y Defguard |
| Opcional | Dominio propio y certificados TLS (si no, se usa uno autofirmado) |

## Uso rápido

```bash
git clone https://github.com/<tu-usuario>/pve-bootstrap.git
cd pve-bootstrap
bash pve-bootstrap.sh
```

| Opción del menú | Qué hace |
|---|---|
| **Configurar** | Pide los datos (o los lee de `pve-bootstrap.env`) y crea la carpeta `infra/` |
| **Crear la ISO** | Descarga la última ISO oficial de Proxmox VE, la verifica (SHA256) y añade la instalación automática |
| **Preparar mi PC** | Instala Terraform y Ansible, crea la clave SSH y añade los accesos en `~/.ssh/config` |
| **Traer datos del servidor** | Copia las contraseñas y el token generados en el servidor y los borra de allí |

## Sin preguntas: archivo de configuración

```bash
cp pve-bootstrap.env.example pve-bootstrap.env
nano pve-bootstrap.env
bash pve-bootstrap.sh --config pve-bootstrap.env
```

Valida todos los valores (IPs en la misma red, sin duplicados, VPN sin solaparse
con la LAN…) y genera `infra/` directamente. `pve-bootstrap.env` está en `.gitignore`.

| Opción | Efecto |
|---|---|
| `--config ARCHIVO` | Valida el archivo, genera `infra/` y crea la ISO (la contraseña de root se pide al crearla) |
| `--solo-config` | Como `--config` (o con `./pve-bootstrap.env`), pero solo genera `infra/`, sin crear la ISO |
| `--auto` | Modo guiado con valores típicos; solo pregunta lo imprescindible |
| `--simple` | Menús con números en vez de flechas |
| `--no-color` | Sin colores (también `NO_COLOR=1`) |

## Qué pasa en el servidor

Al terminar la instalación, el *first-boot hook* de Proxmox ejecuta
`server/first-boot.sh` una sola vez:

1. Activa el repositorio `pve-no-subscription` y actualiza el sistema
2. Crea el usuario administrador (sudo y web de Proxmox) y deja SSH solo con clave
3. Crea el usuario `terraform@pve` con su token de API
4. Descarga la plantilla Debian 13 y la imagen cloud
5. Crea la **VM de Defguard** (Docker: Core, PostgreSQL, Edge y Gateway)
6. Crea el **CT de nginx** con tus certificados (o uno autofirmado)
7. Comprueba que todos los servicios responden
8. Escribe `/root/INSTALACION-DATOS.md` con contraseñas, token, estado y pasos pendientes

Las contraseñas se generan **en el servidor**, nunca en tu ordenador ni en la ISO.
El registro completo queda en `/var/log/pve-bootstrap.log`.

## Estructura generada

```
infra/
├── server/        contenido de la ISO (answer.toml, first-boot.sh, nginx, cloud-init)
├── terraform/     provider configurado y ejemplo de VM
├── ansible/       update-certs.yml, actualizar.yml
├── privado/       certificados, ISOs, contraseñas y datos (en .gitignore)
├── pve-bootstrap.env
├── VARIABLES.md   referencia de todas las variables
└── README.md      pasos concretos con tus valores
```

`infra/` puede usarse como repositorio privado de tu infraestructura: su
`.gitignore` ya excluye `privado/`.

## Seguridad

- La ISO incluye la clave privada de tus certificados: guarda el USB como una contraseña.
- El panel de Defguard solo es accesible desde la LAN y la VPN; solo el enrollment es público.
- `INSTALACION-DATOS.md` contiene contraseñas: tráelo con la opción 4 y bórralo del servidor.
- Revisa `infra/server/first-boot.sh` antes de crear la ISO: es exactamente lo que se ejecutará.

## Después de instalar

- **Router:** TCP 80/443 → nginx · UDP de WireGuard → Defguard
- **DNS:** enrollment y VPN → tu IP pública (VPN sin proxy de Cloudflare); panel → IP privada de nginx
- **Asistente de Defguard** en el navegador

`INSTALACION-DATOS.md` incluye estos pasos con tus valores.

## Compatibilidad

| Componente | Versión |
|---|---|
| Proxmox VE | 9.x |
| Sistema de las máquinas | Debian 13 |
| Terraform | 1.5+ (provider `bpg/proxmox`) |
| Bash | 3.2+ (macOS), 4+ y 5+ (Linux, Git Bash, WSL) |

## Contribuir

Los issues y pull requests son bienvenidos. Las plantillas de todo lo que se
genera están en `templates/`, así que se pueden adaptar sin tocar el script.

## Licencia

[MIT](LICENSE)
