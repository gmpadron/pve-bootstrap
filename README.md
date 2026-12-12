<div align="center">

<h1>pve-bootstrap</h1>

<h3>Instalación de Proxmox VE preparada para Terraform y Ansible</h3>

<p>Genera una ISO de instalación automática que deja el servidor con acceso VPN (WireGuard),<br>proxy reverso con TLS y API configurada para desplegar servicios como código.</p>

<p><img alt="Proxmox VE 9" src="https://img.shields.io/badge/Proxmox_VE-9-E57000?style=flat-square&logo=proxmox&logoColor=white"> <img alt="WireGuard" src="https://img.shields.io/badge/WireGuard-Defguard-88171A?style=flat-square&logo=wireguard&logoColor=white"> <img alt="nginx" src="https://img.shields.io/badge/nginx-TLS-009639?style=flat-square&logo=nginx&logoColor=white"> <img alt="Terraform" src="https://img.shields.io/badge/Terraform-7B42BC?style=flat-square&logo=terraform&logoColor=white"> <img alt="Ansible" src="https://img.shields.io/badge/Ansible-EE0000?style=flat-square&logo=ansible&logoColor=white"> <img alt="MIT" src="https://img.shields.io/badge/licencia-MIT-blue?style=flat-square"></p>

<p><sub>Linux · macOS · Windows (Git Bash / WSL)</sub></p>

<p><a href="#uso-rápido"><b>Uso</b></a> &nbsp;·&nbsp; <a href="#varios-servidores"><b>Varios servidores</b></a> &nbsp;·&nbsp; <a href="#sin-preguntas-archivo-de-configuración"><b>Configuración</b></a> &nbsp;·&nbsp; <a href="#qué-pasa-en-el-servidor"><b>Proceso de instalación</b></a> &nbsp;·&nbsp; <a href="#seguridad"><b>Seguridad</b></a></p>

</div>

<br>

---

## Características

| | |
|---|---|
| **Asistente interactivo** | Interfaz de terminal con menús y validación de cada dato |
| **Modo sin preguntas** | Un archivo `.env` y un comando. Repetible y versionable |
| **Una ISO por servidor** | Descarga Proxmox VE, la verifica y añade la instalación y configuración completas |
| **Varios servidores** | Independientes o en cluster: un `.env` por servidor y los nodos se unen solos al cluster |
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

| Menú | Opción | Qué hace |
|---|---|---|
| **Servidores** | Añadir servidor | Pide los datos de un servidor nuevo, lo guarda en el siguiente `.env` y crea su ISO |
| | Editar un servidor | Vuelve a preguntar con los datos de uno que ya existe y rehace su ISO |
| | Crear ISOs desde los .env | Valida todos los `.env` y crea la ISO de los que elijas (o de todos a la vez) |
| **Mi PC** | Preparar mi PC | Instala Terraform y Ansible, crea la clave SSH y añade los accesos en `~/.ssh/config` |
| | Traer datos | Copia las contraseñas y el token de cada servidor y los borra de allí |
| | Unir nodos al cluster | Une cada nodo al cluster de su servidor principal |

## Varios servidores

Cada servidor tiene su propio `.env`: `pve-bootstrap.env` es el **01**,
`pve-bootstrap-02.env` el **02**, `pve-bootstrap-03.env` el **03**… Cada uno es de
un tipo (`TIPO`):

| Tipo | Qué lleva | Para qué |
|---|---|---|
| `independiente` | Proxmox + Defguard + nginx, con su propio token de Terraform | Un servidor (o un sitio) que funciona solo |
| `nodo` | Solo Proxmox (usuario, SSH, plantillas, discos) | Unirse al cluster de otro servidor (`CLUSTER=01`) |

Los `.env` se comprueban entre sí (nombres e IPs repetidos, que cada nodo esté en la
red de su principal) antes de crear cualquier ISO. Puedes preparar todos y crear las
ISOs a la vez.

Unir un nodo se hace desde tu ordenador (**Mi PC → Unir nodos al cluster**): crea el
cluster en el principal si aún no existe, une el nodo entrando con tu clave SSH (sin
contraseñas) y vuelve a añadir sus discos extra como `datos1-<nodo>`. Con 2 nodos
avisa de que hace falta un tercer voto (QDevice).

## Sin preguntas: archivo de configuración

```bash
cp pve-bootstrap.env.example pve-bootstrap.env
nano pve-bootstrap.env
bash pve-bootstrap.sh --config pve-bootstrap.env
```

Valida todos los valores (IPs en la misma red, sin duplicados, VPN sin solaparse
con la LAN…) y genera `iac/` e `infra/` directamente. Los `.env` están en `.gitignore`.

| Opción | Efecto |
|---|---|
| `--config ARCHIVO` | Valida ese `.env` (y que no choque con los demás), genera su carpeta y crea su ISO |
| `--solo-config` | Valida todos los `.env` (o solo el de `--config`) y regenera `iac/` e `infra/`, sin crear ISOs |
| `--auto` | Añadir servidor con valores típicos; solo pregunta lo imprescindible |
| `--simple` | Menús con números en vez de flechas |
| `--no-color` | Sin colores (también `NO_COLOR=1`) |

## Qué pasa en el servidor

Al terminar la instalación, el *first-boot hook* de Proxmox ejecuta
`first-boot.sh` una sola vez. En un servidor independiente:

1. Activa el repositorio `pve-no-subscription` y actualiza el sistema
2. Crea el usuario administrador (sudo y web de Proxmox) y deja SSH solo con clave
3. Crea el usuario `terraform@pve` con su token de API
4. Descarga la plantilla Debian 13 y la imagen cloud
5. Crea la **VM de Defguard** (Docker: Core, PostgreSQL, Edge y Gateway)
6. Crea el **CT de nginx** con tus certificados (o uno autofirmado)
7. Comprueba que todos los servicios responden
8. Escribe `/root/INSTALACION-DATOS.md` con contraseñas, token, estado y pasos pendientes

En un nodo solo se hacen los pasos 1, 2 y 4 (y los discos extra): los usuarios, el
token, Defguard y nginx son los del servidor principal.

Las contraseñas se generan **en el servidor**, nunca en tu ordenador ni en la ISO.
El registro completo queda en `/var/log/pve-bootstrap.log`.

## Estructura generada

```
pve-bootstrap/             (la carpeta del proyecto)
├── iac/                   Infrastructure as Code: TU ENTORNO DE TRABAJO
│   ├── terraform/
│   │   ├── ejemplo-vm.tf.example
│   │   └── 01-pve01/      un Terraform (y un state) por servidor independiente;
│   │                      los nodos de un cluster van en el de su principal
│   └── ansible/
│       ├── playbooks/     actualizar.yml, update-certs.yml
│       └── inventory/     pve-bootstrap.yml (todos los servidores) y los tuyos
└── infra/                 LO QUE GENERA EL SCRIPT
    ├── README.md          carpetas, pasos y ficha de cada servidor
    ├── bootstrap/         lo que va dentro de cada ISO (se rehace al guardar)
    │   ├── 01-pve01/      answer.toml, first-boot.sh…
    │   └── 02-pve02/
    └── secrets/
        ├── certs/         tus certificados (para todos; o certs/NN-nombre/ para uno)
        ├── isos/          la ISO oficial y la de cada servidor (01-pve01.iso…)
        └── data/01-pve01/ contraseñas y token que genera el servidor
```

**Quién toca qué:** en `iac/` trabajas tú. Todo es tuyo menos lo que empieza por
`pve-bootstrap.` (`pve-bootstrap.auto.tfvars` e `inventory/pve-bootstrap.yml`), que el
script rehace; lo demás que crea ahí se crea una vez. `infra/` es del script. La
configuración de cada servidor vive solo en su `.env`.

`iac/` e `infra/` están en el `.gitignore` del proyecto. `iac/` puede ser tu propio
repositorio git: trae su `.gitignore` para el state de Terraform.

## Seguridad

- La ISO incluye la clave privada de tus certificados: guarda el USB como una contraseña.
- El panel de Defguard solo es accesible desde la LAN y la VPN; solo el enrollment es público.
- `INSTALACION-DATOS.md` contiene contraseñas: tráelo con **Mi PC → Traer datos** y bórralo del servidor.
- Revisa `infra/bootstrap/NN-nombre/first-boot.sh` antes de crear la ISO: es exactamente lo que se ejecutará.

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

| Carpeta | Qué hay |
|---|---|
| `pve-bootstrap.sh` | El script: opciones, menús y el flujo de cada opción |
| `lib/` | Partes del script por tema, y `iso-build.sh`, que crea la ISO |
| `templates/` | Plantillas de todo lo que se genera |
| `tests/smoke.sh` | Prueba rápida, sin servidor ni Docker: genera, valida y crea una ISO |

Antes de enviar un cambio:

```bash
shellcheck -S error pve-bootstrap.sh lib/*.sh templates/bootstrap/*.sh tests/*.sh
bash tests/smoke.sh
```

GitHub Actions ejecuta lo mismo en cada push y pull request.

## Licencia

[MIT](LICENSE)
