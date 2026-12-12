# shellcheck shell=bash
# =============================================================================
#  lib/generar.sh — Generar infra/ e iac/ desde las plantillas
#  Lo carga pve-bootstrap.sh; no se ejecuta solo.
# =============================================================================

PH_VARS="PVE_IP PREFIX GATEWAY DNS LAN_CIDR NODE_NAME DOMAIN DISK DISK_ANSWER DISK_TXT EXTRA_DISKS MAC MAC_FILTER KEYBOARD COUNTRY TIMEZONE
NGINX_IP DEFGUARD_IP NGINX_VMID DEFGUARD_VMID DATASTORE BRIDGE ENROLL_DOMAIN PANEL_DOMAIN VPN_DOMAIN
VPN_CIDR WG_PORT ADMIN_USER ADMIN_EMAIL SSH_PUB_PATH SSH_PUB_KEY GEN_DATE
TIPO CLUSTER SRV_ID PRINCIPAL_ID TIPO_TXT CLUSTER_NODES TOKEN_LINE"

# render PLANTILLA DESTINO: copia cambiando cada @@VAR@@ por su valor
render() {
  local src="$1" dst="$2" content v
  # bash 5.2+: que un & en un valor no se cambie por el texto buscado
  shopt -u patsub_replacement 2>/dev/null
  content=$(cat "$src"; printf x); content="${content%x}"
  for v in $PH_VARS; do content="${content//@@$v@@/${!v}}"; done
  mkdir -p "$(dirname "$dst")"
  printf '%s' "$content" > "$dst"
}
# Igual, pero solo si no existe: en iac/ lo que crea el script pasa a ser tuyo
render_once() { [ -e "$2" ] || render "$1" "$2"; }

# Líneas de pve-bootstrap.envrc que exportan el token: con TERRAFORM_TOKEN_CMD, o del
# archivo que deja Mi PC → Traer datos
token_line() {
  if [ -n "$TERRAFORM_TOKEN_CMD" ]; then
    TOKEN_LINE="# Token desde TERRAFORM_TOKEN_CMD (de tu .env)
if PROXMOX_VE_API_TOKEN=\"\$($TERRAFORM_TOKEN_CMD)\" && [ -n \"\$PROXMOX_VE_API_TOKEN\" ]; then
  export PROXMOX_VE_API_TOKEN
else
  unset PROXMOX_VE_API_TOKEN
  echo \"pve-bootstrap: no pude leer el token con TERRAFORM_TOKEN_CMD\" >&2
fi"
  else
    TOKEN_LINE="# Token desde el archivo de Mi PC → Traer datos (pon TERRAFORM_TOKEN_CMD en tu .env
# para leerlo de tu gestor de contraseñas)
t=../../../infra/secrets/data/$SRV_ID/proxmox_token
if [ -f \"\$t\" ]; then
  export PROXMOX_VE_API_TOKEN=\"\$(cat \"\$t\")\"
else
  echo \"pve-bootstrap: no hay token en \$t (Mi PC → Traer datos, o TERRAFORM_TOKEN_CMD)\" >&2
fi
unset t"
  fi
}

# Terraform del servidor cargado (independiente); sus nodos se gestionan desde aquí.
# versions.tf, variables.tf y .envrc se crean una vez; pve-bootstrap.* se rehacen siempre.
write_tf() {
  [ -d "$TPL_DIR/terraform" ] || die "No encuentro las plantillas en $TPL_DIR (clona el repo completo)."
  CLUSTER_NODES=$(cluster_members "$SRV_NUM" | awk '{printf "%s\"%s\"", (NR > 1 ? ", " : ""), $0}')
  CLUSTER_NODES="[$CLUSTER_NODES]"
  render_once "$TPL_DIR/terraform/versions.tf"  "$TF_DIR/versions.tf"
  render_once "$TPL_DIR/terraform/variables.tf" "$TF_DIR/variables.tf"
  render "$TPL_DIR/terraform/pve-bootstrap.auto.tfvars" "$TF_DIR/pve-bootstrap.auto.tfvars"
  token_line
  render "$TPL_DIR/terraform/pve-bootstrap.envrc" "$TF_DIR/pve-bootstrap.envrc"
  render_once "$TPL_DIR/terraform/envrc" "$TF_DIR/.envrc"
  render_once "$TPL_DIR/terraform/ejemplo-vm.tf.example" "$IAC_DIR/terraform/ejemplo-vm.tf.example"
}

# Inventario de Ansible con todos los servidores (se rehace; tus hosts, en otro archivo de inventory/)
write_inventory() {
  mkdir -p "$IAC_DIR/ansible/inventory"
  all_info | awk -F'|' '
    NF > 4 { n++; node[n]=$4; ip[n]=$5; tipo[n]=$2; ngx[n]=$7; dg[n]=$8; adm[n]=$10 }
    function grp(name, kind,   i, c) {
      c = 0
      for (i = 1; i <= n; i++) if (kind == "proxmox" || tipo[i] != "nodo") c++
      if (c == 0) { printf "    %s:\n      hosts: {}\n", name; return }
      printf "    %s:\n      hosts:\n", name
      for (i = 1; i <= n; i++) {
        if (kind == "proxmox") printf "        %s:\n          ansible_host: %s\n          ansible_user: root\n", node[i], ip[i]
        else if (tipo[i] != "nodo" && kind == "nginx") printf "        nginx-%s:\n          ansible_host: %s\n          ansible_user: root\n", node[i], ngx[i]
        else if (tipo[i] != "nodo" && kind == "defguard") printf "        defguard-%s:\n          ansible_host: %s\n          ansible_user: %s\n          ansible_become: true\n", node[i], dg[i], adm[i]
      }
    }
    END {
      print "# Generado por pve-bootstrap.sh con todos los servidores: se rehace al guardar uno."
      print "# Tus propios hosts, en otro archivo de esta carpeta (Ansible los lee todos)."
      print "all:"
      print "  children:"
      grp("proxmox", "proxmox"); grp("nginx", "nginx"); grp("defguard", "defguard")
    }' > "$IAC_DIR/ansible/inventory/pve-bootstrap.yml"
}

# Sección del README para el servidor cargado
readme_server() {
  local extra="no se tocan"
  [ "$EXTRA_DISKS" = all ] && extra="se borran y se añaden como \`datos1\`, \`datos2\`…"
  printf '### %s — %s\n\n' "$SRV_ID" "$TIPO_TXT"
  printf '| Qué | Valor |\n|---|---|\n'
  printf '| Proxmox | `%s` · https://%s:8006 |\n' "$NODE_NAME" "$PVE_IP"
  printf '| Red | %s · gateway %s · DNS %s |\n' "$LAN_CIDR" "$GATEWAY" "$DNS"
  printf '| Disco (se borra) | **%s** |\n| Otros discos | %s |\n| Tarjeta de red | `%s` |\n' "$DISK_TXT" "$extra" "$MAC"
  if [ "$TIPO" = nodo ]; then
    printf '| Cluster | se une al de `%s` (**Mi PC → Unir nodos al cluster**) |\n' "$PRINCIPAL_ID"
    printf '| Terraform | `iac/terraform/%s/` con `node_name = "%s"` |\n' "$PRINCIPAL_ID" "$NODE_NAME"
  else
    printf '| nginx | CT %s · %s |\n| Defguard | VM %s · %s |\n' "$NGINX_VMID" "$NGINX_IP" "$DEFGUARD_VMID" "$DEFGUARD_IP"
    printf '| Dominios | panel `%s` (solo LAN/VPN) · enrollment `%s` · VPN `%s` |\n' "$PANEL_DOMAIN" "$ENROLL_DOMAIN" "$VPN_DOMAIN"
    printf '| VPN | %s · UDP %s |\n' "$VPN_CIDR" "$WG_PORT"
    printf '| Terraform | `iac/terraform/%s/` |\n' "$SRV_ID"
  fi
  printf '| Usuario | `%s` (%s) |\n' "$ADMIN_USER" "$ADMIN_EMAIL"
  printf '| Archivos | ISO `infra/secrets/isos/%s.iso` · datos `infra/secrets/data/%s/` |\n\n' "$SRV_ID" "$SRV_ID"
}

# README de infra/: carpetas, cómo se usa y un resumen de cada servidor
write_readme() {
  local f
  {
    cat <<EOF
# Infraestructura

Generado por \`pve-bootstrap.sh\` el $GEN_DATE. Se rehace cada vez que guardas un servidor:
no lo edites. La configuración de cada servidor está en su \`.env\` (\`pve-bootstrap.env\` es
el 01, \`pve-bootstrap-02.env\` el 02…). Las rutas de este README son desde la carpeta del
proyecto.

## Carpetas

| Carpeta | Qué hay | Quién la cambia |
|---|---|---|
| \`iac/terraform/NN-nombre/\` | Terraform de cada servidor independiente (y de sus nodos) | Tú. El script solo rehace \`pve-bootstrap.auto.tfvars\` |
| \`iac/ansible/\` | Playbooks e inventario | Tú. El script solo rehace \`inventory/pve-bootstrap.yml\` |
| \`infra/bootstrap/NN-nombre/\` | Lo que va dentro de la ISO de cada servidor | El script (se rehace entero) |
| \`infra/secrets/\` | \`certs/\`, \`isos/\` y \`data/NN-nombre/\` (contraseñas, token) | Tú y el script |

\`iac/\` e \`infra/\` están en el \`.gitignore\` del proyecto. \`iac/\` puede ser tu propio
repositorio git (ya trae su \`.gitignore\` para el state); \`infra/secrets/\` nunca debe ir a git.

En \`iac/\`, todo es tuyo menos lo que empieza por \`pve-bootstrap.\`: lo demás que crea el
script (\`versions.tf\`, \`variables.tf\`, playbooks…) se crea una vez y no se vuelve a tocar.
Si quieres la versión nueva de alguno, bórralo y vuelve a guardar un servidor.

## Instalar un servidor

1. **Servidores → Crear ISOs**: crea \`infra/secrets/isos/NN-nombre.iso\` con lo de
   \`infra/bootstrap/NN-nombre/\` y tus certificados (\`infra/secrets/certs/\`, o
   \`infra/secrets/certs/NN-nombre/\` si ese servidor usa otros).
2. Grábala en un USB (balenaEtcher), arranca el servidor desde él y elige **Automated
   Installation**. ⚠️ Borra el disco que pone en su ficha (abajo).
3. Espera 20-30 min: el primer arranque lo configura todo.
4. **Mi PC → Traer datos**: copia sus contraseñas y su token a \`infra/secrets/data/NN-nombre/\`.
5. Si es un nodo: **Mi PC → Unir nodos al cluster**. Si es independiente: router, DNS y
   Defguard, como explica su \`INSTALACION-DATOS.md\`.

Antes: comprueba tus backups, que el DHCP del router no reparta las IPs de abajo y que
el disco y la tarjeta de red son los del servidor (\`lsblk\`, \`ip link\`).

## Terraform

Cada servidor independiente tiene su carpeta y su state: un \`apply\` en una nunca toca otra.
Los nodos de un cluster se gestionan desde la carpeta de su principal, con \`node_name\`.
La VM de Defguard y el CT de nginx los crea la ISO: Terraform no los gestiona.

\`\`\`bash
cd iac/terraform/01-nombre                    # con direnv, aquí se carga el token
cp ../ejemplo-vm.tf.example ejemplo-vm.tf     # una VM de prueba
ssh-add -l                                    # tu clave SSH, la usa el provider
terraform init && terraform plan
\`\`\`

**El token** (\`terraform@pve!tf=...\`) no tiene que estar en el proyecto. Cada carpeta trae
\`pve-bootstrap.envrc\`, que lo carga en \`PROXMOX_VE_API_TOKEN\`:

- Con \`TERRAFORM_TOKEN_CMD\` en el \`.env\` del servidor, ejecuta ese comando (por ejemplo,
  la herramienta de terminal de tu gestor de contraseñas, que te pedirá permiso).
- Sin él, lo lee del archivo que deja **Mi PC → Traer datos**.

Con [direnv](https://direnv.net) se carga solo al entrar en la carpeta y se borra al salir
(la primera vez, \`direnv allow\`). Sin direnv: \`source pve-bootstrap.envrc\` (dura lo que
dure la terminal). También puedes pegarlo a mano sin que se vea:
\`read -rs PROXMOX_VE_API_TOKEN && export PROXMOX_VE_API_TOKEN\`.

## Ansible

\`\`\`bash
cd iac/ansible
ansible-playbook playbooks/actualizar.yml      # actualiza todos los hosts
ansible-playbook playbooks/update-certs.yml    # nginx con los certificados de infra/secrets/certs/
\`\`\`

## Servidores

EOF
    env_files | while IFS= read -r f; do ( load_env "$f" nokey; validate_all >/dev/null 2>&1; derive; readme_server ); done
  } > "$INFRA_DIR/README.md"
}

# Lo común a todos: ansible, .gitignore, carpetas de secrets, inventario y README
write_shared() {
  local f
  while IFS= read -r f; do
    render_once "$f" "$IAC_DIR/ansible/${f#"$TPL_DIR/ansible/"}"
  done < <(find "$TPL_DIR/ansible" -type f | sort)
  render "$TPL_DIR/.gitignore" "$INFRA_DIR/.gitignore"
  render_once "$TPL_DIR/iac.gitignore" "$IAC_DIR/.gitignore"
  mkdir -p "$SECRETS_DIR/certs" "$SECRETS_DIR/isos" "$SECRETS_DIR/data"
  chmod 700 "$SECRETS_DIR" "$SECRETS_DIR/data" 2>/dev/null
  write_inventory
  write_readme
}

# Escribe bootstrap/ del servidor cargado, su Terraform y lo común de infra/
generate_server() {
  derive
  fix_srv_dirs
  mkdir -p "$SRV_DIR" "$SRV_DATA" "$SECRETS_DIR/data"
  chmod 700 "$SECRETS_DIR" "$SECRETS_DIR/data" "$SRV_DATA" 2>/dev/null
  # bootstrap/ es del script: se rehace entero (así no quedan archivos que ya no aplican)
  rm -f "$SRV_DIR"/*
  local f n
  for f in "$TPL_DIR"/bootstrap/*; do
    n="${f##*/}"
    if [ "$TIPO" = nodo ]; then
      case "$n" in nginx-defguard.conf|defguard-user-data.yaml) continue ;; esac
    fi
    render "$f" "$SRV_DIR/$n"
  done
  # Terraform: uno por servidor independiente; un nodo se añade al de su principal
  if [ "$TIPO" = nodo ]; then
    local pf; pf=$(env_file "$CLUSTER")
    [ -f "$pf" ] && ( load_env "$pf"; derive; write_tf )
  else
    write_tf
  fi
  write_shared
  printf '  %s infra/bootstrap/%s %s(y iac/terraform/%s)%s\n' "$OK" "$SRV_ID" "$D" "$PRINCIPAL_ID" "$N"
}
