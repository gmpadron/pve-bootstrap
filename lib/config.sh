# shellcheck shell=bash
# =============================================================================
#  lib/config.sh — Configuración: valores por defecto, varios servidores, leer/guardar/validar el .env
#  Lo carga pve-bootstrap.sh; no se ejecuta solo.
# =============================================================================

set_defaults() {
  TIPO="independiente"; CLUSTER=""
  PVE_IP="192.168.1.200"; PREFIX="24"; GATEWAY=""; DNS="1.1.1.1"
  NODE_NAME="pve01"; DISK=""; MAC=""; EXTRA_DISKS=""; KEYBOARD="en-us"; COUNTRY="us"; TIMEZONE="UTC"
  NGINX_IP=""; DEFGUARD_IP=""; NGINX_VMID="100"; DEFGUARD_VMID="110"; DATASTORE="local-lvm"; BRIDGE="vmbr0"
  DOMAIN=""; ENROLL_SUB="enroll"; PANEL_SUB="defguard"; VPN_SUB="vpn"
  VPN_CIDR="10.10.0.0/24"; WG_PORT="51820"
  ADMIN_USER="admin"; ADMIN_EMAIL=""; SSH_PUB_PATH=""; SSH_PUB_KEY="PENDIENTE"
  TERRAFORM_TOKEN_CMD=""
}
set_defaults

ENV_VARS="TIPO CLUSTER PVE_IP PREFIX GATEWAY DNS NODE_NAME DISK EXTRA_DISKS MAC KEYBOARD COUNTRY TIMEZONE NGINX_IP DEFGUARD_IP
NGINX_VMID DEFGUARD_VMID DATASTORE BRIDGE DOMAIN ENROLL_SUB PANEL_SUB VPN_SUB VPN_CIDR WG_PORT
ADMIN_USER ADMIN_EMAIL SSH_PUB_KEY SSH_PUB_PATH TERRAFORM_TOKEN_CMD"

# Zona horaria del sistema como valor por defecto
detect_tz() {
  local t=""
  if [ -L /etc/localtime ]; then
    t=$(readlink /etc/localtime)
    case "$t" in *zoneinfo/*) t="${t#*zoneinfo/}" ;; *) t="" ;; esac
  fi
  [ -z "$t" ] && [ -f /etc/timezone ] && t=$(head -n 1 /etc/timezone)
  [ -n "$t" ] && v_tz "$t" && TIMEZONE="$t"
}

# Primera clave del agente SSH (1Password, Bitwarden, llavero de macOS...)
agent_key() {
  has ssh-add || return 1
  local k; k=$(ssh-add -L 2>/dev/null | head -n 1)
  [ -n "$k" ] && v_sshkey "$k" || return 1
  SSH_PUB_KEY="$k"
}

# Clave pública sin preguntar: SSH_PUB_KEY > archivo SSH_PUB_PATH > agente SSH
load_ssh_key() {
  if [ -n "$SSH_PUB_KEY" ] && [ "$SSH_PUB_KEY" != PENDIENTE ]; then SSH_KEY_SRC="$(basename "$CFG_FILE")"; return; fi
  local real; real=$(expand_path "${SSH_PUB_PATH:-~/.ssh/id_ed25519.pub}")
  if [ -f "$real" ]; then SSH_PUB_KEY=$(head -n 1 "$real" | tr -d '\r'); SSH_KEY_SRC="$SSH_PUB_PATH"
  elif agent_key; then SSH_KEY_SRC="agente SSH"
  else SSH_PUB_KEY="PENDIENTE"; SSH_KEY_SRC=""; fi
}

# pve-bootstrap.env es el servidor 01, pve-bootstrap-02.env el 02, y así hasta el 99:
# el número coincide con el del nombre por defecto (pve01, pve02...). No hay 00, y un
# pve-bootstrap-00.env o -01.env no se usa (el 01 es pve-bootstrap.env).
# Cada uno tiene su carpeta NN-nombre en infra/bootstrap, iac/terraform (si es
# independiente) e infra/secrets/data, y su ISO en infra/secrets/isos/NN-nombre.iso
env_num() {
  local b="${1##*/}"
  case "$b" in
    pve-bootstrap.env) echo 01 ;;
    pve-bootstrap-0[01].env) ;;
    pve-bootstrap-[0-9][0-9].env) b="${b#pve-bootstrap-}"; echo "${b%.env}" ;;
  esac
}
env_file() { if [ "$1" = 01 ]; then echo "$CFG_DIR/pve-bootstrap.env"; else echo "$CFG_DIR/pve-bootstrap-$1.env"; fi; }
env_files() {
  local f
  [ -f "$CFG_DIR/pve-bootstrap.env" ] && echo "$CFG_DIR/pve-bootstrap.env"
  for f in "$CFG_DIR"/pve-bootstrap-[0-9][0-9].env; do
    [ -f "$f" ] && [ -n "$(env_num "$f")" ] && echo "$f"
  done
}
# pve-bootstrap-00.env o -01.env no se usan: aviso para que no se pierdan en silencio
warn_bad_envs() {
  local f
  for f in "$CFG_DIR"/pve-bootstrap-0[01].env; do
    [ -f "$f" ] && printf '  %s %s no se usa: el servidor 01 es pve-bootstrap.env; los demás van del -02 al -99\n' "$WARN" "$(basename "$f")"
  done
  return 0
}
next_num() {
  local i=1 n
  while [ "$i" -le 99 ]; do
    n=$(printf '%02d' "$i"); [ -f "$(env_file "$n")" ] || { echo "$n"; return 0; }
    i=$((i + 1))
  done
  return 1
}

# Rutas del servidor actual (CFG_FILE). load_env lo llama; vuelve a llamarlo si cambias NODE_NAME
set_server() {
  local f="${1:-$CFG_FILE}"
  SRV_NUM=$(env_num "$f"); [ -n "$SRV_NUM" ] || SRV_NUM="01"
  SRV_ID="$SRV_NUM-$NODE_NAME"
  SRV_DIR="$INFRA_DIR/bootstrap/$SRV_ID"      # lo que va en la ISO
  SRV_DATA="$SECRETS_DIR/data/$SRV_ID"            # contraseñas, token, marcas
  SRV_ISO="$SECRETS_DIR/isos/$SRV_ID.iso"
  TF_DIR="$IAC_DIR/terraform/$SRV_ID"
}

# Si cambiaste el nombre del nodo, sus carpetas (NN-nombre) se renombran en vez de duplicarse
fix_srv_dirs() {
  local base d
  for base in "$INFRA_DIR/bootstrap" "$IAC_DIR/terraform" "$SECRETS_DIR/data" "$SECRETS_DIR/certs"; do
    for d in "$base/$SRV_NUM"-*; do
      [ -d "$d" ] && [ "$d" != "$base/$SRV_ID" ] && [ ! -e "$base/$SRV_ID" ] && mv "$d" "$base/$SRV_ID"
    done
  done
  for d in "$SECRETS_DIR/isos/$SRV_NUM"-*.iso; do
    [ -f "$d" ] && [ "$d" != "$SRV_ISO" ] && [ ! -e "$SRV_ISO" ] && mv "$d" "$SRV_ISO"
  done
}

# Datos básicos de un .env, sin tocar la configuración cargada:
#   NUM|TIPO|CLUSTER|NODE_NAME|PVE_IP|PREFIX|NGINX_IP|DEFGUARD_IP|ID|ADMIN_USER
env_info() {
  ( load_env "$1" nokey >/dev/null 2>&1 || exit 0
    [ -z "$NGINX_IP" ] && NGINX_IP="$(first3 "$PVE_IP").201"
    [ -z "$DEFGUARD_IP" ] && DEFGUARD_IP="$(first3 "$PVE_IP").202"
    printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "$SRV_NUM" "$TIPO" "$CLUSTER" "$NODE_NAME" \
      "$PVE_IP" "$PREFIX" "$NGINX_IP" "$DEFGUARD_IP" "$SRV_ID" "$ADMIN_USER" )
}
all_info() { local f; env_files | while IFS= read -r f; do env_info "$f"; done; }
env_id() { all_info | awk -F'|' -v n="$1" '$1==n {print $9}'; }
# Nodos de un cluster: el principal y los nodos que apuntan a él
cluster_members() { all_info | awk -F'|' -v c="$1" '$1==c || ($2=="nodo" && $3==c) {print $4}'; }

# Comprueba los .env entre sí: nombres e IPs repetidos, y que cada nodo apunte a un
# servidor independiente de su misma red. Devuelve 1 si hay errores.
check_envs() {
  local info dup bad=0 num tipo cl node ip pfx ngx dg id adm pinfo ptipo pip ppfx pid padm
  info=$(all_info)
  [ -n "$info" ] || return 0
  dup=$(printf '%s\n' "$info" | cut -d'|' -f4 | tr 'A-Z' 'a-z' | sort | uniq -d)
  [ -n "$dup" ] && { printf '  %s Nombre de nodo repetido en varios .env: %s\n' "$KO" "$(echo $dup)"; bad=1; }
  dup=$(printf '%s\n' "$info" | awk -F'|' '{print $5; if ($2 != "nodo") {print $7; print $8}}' | sort | uniq -d)
  [ -n "$dup" ] && { printf '  %s IP repetida en varios .env: %s\n' "$KO" "$(echo $dup)"; bad=1; }
  while IFS='|' read -r num tipo cl node ip pfx ngx dg id adm; do
    [ "$tipo" = nodo ] || continue
    pinfo=$(printf '%s\n' "$info" | awk -F'|' -v c="$cl" '$1==c')
    if [ -z "$cl" ] || [ -z "$pinfo" ]; then
      printf '  %s %s es un nodo, pero CLUSTER=%s no es ningún .env\n' "$KO" "$id" "${cl:-(vacío)}"; bad=1; continue
    fi
    IFS='|' read -r _ ptipo _ _ pip ppfx _ _ pid padm <<EOF
$pinfo
EOF
    if [ "$ptipo" = nodo ]; then
      printf '  %s %s se une a %s, que es otro nodo: CLUSTER tiene que ser un servidor independiente\n' "$KO" "$id" "$pid"; bad=1; continue
    fi
    if v_ip "$ip" && v_ip "$pip" && v_prefix "$ppfx" && [ "$(net_of "$ip" "$ppfx")" != "$(net_of "$pip" "$ppfx")" ]; then
      printf '  %s %s (%s) no está en la red de %s (%s/%s): un cluster necesita la misma red\n' "$KO" "$id" "$ip" "$pid" "$pip" "$ppfx"; bad=1
    fi
    [ "$adm" != "$padm" ] && printf '  %s %s usa el usuario %s y %s usa %s: en el cluster mandan los usuarios de %s\n' \
      "$WARN" "$id" "$adm" "$pid" "$padm" "$pid"
  done <<EOF
$info
EOF
  return $bad
}

# Primera IP libre después de $1 que no use ningún .env ni esté en la lista $2
free_ip() {
  local n used="$2 $(all_info | awk -F'|' '{printf "%s %s %s ", $5, $7, $8}')" ip
  n=$(ip_to_int "$1")
  while :; do
    n=$((n + 1)); ip=$(int_to_ip "$n")
    case " $used " in *" $ip "*) ;; *) echo "$ip"; return ;; esac
  done
}

# Carga pve-bootstrap.env sin ejecutarlo: solo CLAVE=valor con claves conocidas.
# load_env ARCHIVO [nokey]: nokey = no buscar la clave SSH en el agente
load_env() {
  local f="${1:-$CFG_FILE}" line k v
  [ -f "$f" ] || return 1
  set_defaults
  SSH_PUB_KEY=""
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in *=*) ;; *) continue ;; esac
    k="${line%%=*}"; v="${line#*=}"
    k="${k#export }"; k="${k// /}"
    case "$v" in
      \'*) v="${v#\'}"; v="${v%%\'*}" ;;
      \"*) v="${v#\"}"; v="${v%%\"*}" ;;
      *)   v="${v%%#*}"; v="${v%"${v##*[![:space:]]}"}" ;;
    esac
    case " $(echo $ENV_VARS) " in *" $k "*) printf -v "$k" '%s' "$v" ;; esac
  done < "$f"
  [ -z "$TIPO" ] && TIPO="independiente"
  # El archivo cargado pasa a ser el servidor actual
  CFG_FILE="$f"; set_server "$f"
  [ "${2:-}" = nokey ] || load_ssh_key
  return 0
}

save_env() {
  local f="$1" name; name=$(basename "$(env_file "$SRV_NUM")")
  {
  cat <<EOF
# =============================================================================
#  $name — servidor $SRV_NUM de pve-bootstrap.sh
#  pve-bootstrap.env es el 01, pve-bootstrap-02.env el 02, y así.
#  Generado el $GEN_DATE. Sin secretos (las contraseñas se generan en el servidor).
#  ⚠️  Tiene datos de tu red: no lo subas a un repo público.
# =============================================================================

# --- Tipo --------------------------------------------------------------------
TIPO='$TIPO'              # independiente = con su Defguard y nginx · nodo = solo Proxmox, se une a un cluster
CLUSTER='$CLUSTER'        # solo nodos: número del servidor al que se une (01 = pve-bootstrap.env)

# --- Red local ---------------------------------------------------------------
PVE_IP='$PVE_IP'          # IP fija del host Proxmox (fuera del rango DHCP)
PREFIX='$PREFIX'          # máscara corta: 24 = 255.255.255.0
GATEWAY='$GATEWAY'        # IP del router
DNS='$DNS'

# --- Servidor (answer.toml) --------------------------------------------------
NODE_NAME='$NODE_NAME'
DISK='$DISK'              # ¡SE BORRA! sda, nvme0n1... o max / min (el mayor / menor, sin USB)
MAC='$MAC'                # tarjeta de red (ip link). auto = la que tenga el cable conectado
EXTRA_DISKS='$EXTRA_DISKS'    # all = borrar los demás discos y añadirlos como datos1, datos2... · vacío = no tocar
KEYBOARD='$KEYBOARD'      # teclado: en-us, en-gb, es, pt-br, de... ("en" solo no vale)
COUNTRY='$COUNTRY'        # código de país de 2 letras
TIMEZONE='$TIMEZONE'
EOF
  if [ "$TIPO" != nodo ]; then
  cat <<EOF

# --- nginx y Defguard --------------------------------------------------------
NGINX_IP='$NGINX_IP'
DEFGUARD_IP='$DEFGUARD_IP'
NGINX_VMID='$NGINX_VMID'
DEFGUARD_VMID='$DEFGUARD_VMID'
DATASTORE='$DATASTORE'
BRIDGE='$BRIDGE'
EOF
  fi
  cat <<EOF

# --- Dominios ----------------------------------------------------------------
DOMAIN='$DOMAIN'
EOF
  if [ "$TIPO" != nodo ]; then
  cat <<EOF
ENROLL_SUB='$ENROLL_SUB'  # enrollment público  -> enroll.<dominio>
PANEL_SUB='$PANEL_SUB'    # panel solo LAN/VPN  -> defguard.<dominio>
VPN_SUB='$VPN_SUB'        # endpoint WireGuard  -> vpn.<dominio>

# --- VPN ---------------------------------------------------------------------
VPN_CIDR='$VPN_CIDR'      # no debe solaparse con tu LAN
WG_PORT='$WG_PORT'
EOF
  fi
  cat <<EOF

# --- Usuario -----------------------------------------------------------------
ADMIN_USER='$ADMIN_USER'
ADMIN_EMAIL='$ADMIN_EMAIL'
# Clave pública SSH. Si está vacía se lee de SSH_PUB_PATH o, si no existe, del agente SSH (1Password, Bitwarden, llavero...)
SSH_PUB_KEY='$SSH_PUB_KEY'
SSH_PUB_PATH='$SSH_PUB_PATH'
EOF
  if [ "$TIPO" != nodo ]; then
  cat <<EOF

# --- Terraform -----------------------------------------------------------------
# Comando que devuelve el token (vacío = se usa el archivo de Mi PC → Traer datos).
# Por ejemplo, la herramienta de terminal de tu gestor de contraseñas. Si necesitas
# comillas dentro, usa comillas dobles.
TERRAFORM_TOKEN_CMD='$TERRAFORM_TOKEN_CMD'
EOF
  fi
  } > "$f"
}

# Valida todo sin preguntar (modo --config). Devuelve 1 si hay errores.
validate_all() {
  ERRS=0
  [ -z "$GATEWAY" ]     && GATEWAY="$(first3 "$PVE_IP").1"
  [ -z "$NGINX_IP" ]    && NGINX_IP="$(first3 "$PVE_IP").201"
  [ -z "$DEFGUARD_IP" ] && DEFGUARD_IP="$(first3 "$PVE_IP").202"
  [ -z "$SSH_PUB_PATH" ] && SSH_PUB_PATH="~/.ssh/id_ed25519.pub"
  { [ -n "$SSH_PUB_KEY" ] && [ "$SSH_PUB_KEY" != PENDIENTE ]; } || load_ssh_key
  _chk() {
    local var="$1" fn="$2" opt="${3:-0}" val="${!1}"
    if [ -z "$val" ] || [ "$val" = PENDIENTE ]; then
      if [ "$opt" = 1 ]; then
        printf -v "$var" '%s' PENDIENTE
        printf '  %s %s queda PENDIENTE\n' "$WARN" "$var"
      else
        printf '  %s %s está vacío\n' "$KO" "$var"; ERRS=1
      fi
      return
    fi
    "$fn" "$val" || { printf '  %s %s=%s → %s\n' "$KO" "$var" "$val" "$VMSG"; ERRS=1; }
  }
  _chk TIPO v_tipo
  [ "$TIPO" = nodo ] && _chk CLUSTER v_num2
  _chk PVE_IP v_ip; _chk PREFIX v_prefix; _chk GATEWAY v_ip; _chk DNS v_ip
  { [ -z "$MAC" ] || [ "$MAC" = PENDIENTE ]; } && MAC="auto"
  _chk NODE_NAME v_label; _chk DISK v_disk_sel 1; _chk MAC v_mac_auto
  [ "$MAC" = auto ] && printf '  %s MAC automática: se usará la tarjeta con el cable conectado (se detecta al instalar)\n' "$WARN"
  _chk KEYBOARD v_keyboard; _chk COUNTRY v_country; _chk TIMEZONE v_tz
  if v_extra "$EXTRA_DISKS"; then
    case "$EXTRA_DISKS" in all|ALL) EXTRA_DISKS="all"
      printf '  %s EXTRA_DISKS=all: se BORRARÁN los demás discos internos y se añadirán como almacenamiento (storage)\n' "$WARN" ;;
      *) EXTRA_DISKS="" ;; esac
  else
    printf '  %s EXTRA_DISKS=%s → %s\n' "$KO" "$EXTRA_DISKS" "$VMSG"; ERRS=1
  fi
  _chk DOMAIN v_domain 1
  if [ "$TIPO" != nodo ]; then
    _chk NGINX_IP v_ip; _chk DEFGUARD_IP v_ip; _chk NGINX_VMID v_vmid; _chk DEFGUARD_VMID v_vmid
    _chk DATASTORE v_word; _chk BRIDGE v_word
    _chk ENROLL_SUB v_label; _chk PANEL_SUB v_label; _chk VPN_SUB v_label
    _chk VPN_CIDR v_cidr; _chk WG_PORT v_port
  fi
  _chk ADMIN_USER v_user; _chk ADMIN_EMAIL v_email 1
  if [ "$SSH_PUB_KEY" = PENDIENTE ]; then
    printf '  %s Sin clave SSH: ni SSH_PUB_KEY, ni %s, ni agente SSH (SSH agent) (queda PENDIENTE)\n' "$WARN" "$SSH_PUB_PATH"
  elif v_sshkey "$SSH_PUB_KEY"; then
    printf '  %s Clave SSH desde %s\n' "$OK" "$SSH_KEY_SRC"
  else
    printf '  %s SSH_PUB_KEY → %s\n' "$KO" "$VMSG"; ERRS=1
  fi
  [ "$ERRS" = 1 ] && return 1
  [ "$DISK" != PENDIENTE ] && DISK=$(norm_disk "$DISK")
  KEYBOARD=$(lower "$KEYBOARD"); COUNTRY=$(lower "$COUNTRY")
  case "$DISK" in
    max) printf '  %s Disco automático: el MAYOR del servidor (sin contar USB), se elige al instalar\n' "$WARN" ;;
    min) printf '  %s Disco automático: el MENOR del servidor (sin contar USB), se elige al instalar\n' "$WARN" ;;
  esac
  [ "$MAC" != auto ] && MAC=$(norm_mac "$MAC")
  [ "$TIPO" != nodo ] && VPN_CIDR="$(net_of "${VPN_CIDR%/*}" "${VPN_CIDR#*/}")/${VPN_CIDR#*/}"
  set_server
  derive
  cross_check
  [ "$ISSUES" = 1 ] && ERRS=1
  [ "$ERRS" = 0 ]
}

cross_check() {
  ISSUES=0
  local lan m ip name dup vnet vp small names="GATEWAY NGINX_IP DEFGUARD_IP"
  [ "$TIPO" = nodo ] && names="GATEWAY"
  lan=$(net_of "$PVE_IP" "$PREFIX"); m=$(mask_int "$PREFIX")
  for name in $names; do
    ip="${!name}"
    if [ "$(( $(ip_to_int "$ip") & m ))" -ne "$(ip_to_int "$lan")" ]; then
      printf '  %s %s (%s) no está en la red %s/%s\n' "$KO" "$name" "$ip" "$lan" "$PREFIX"; ISSUES=1
    fi
  done
  LAN_CIDR="$lan/$PREFIX"
  if [ "$TIPO" = nodo ]; then
    [ "$PVE_IP" = "$GATEWAY" ] && { printf '  %s La IP del host es la del gateway\n' "$KO"; ISSUES=1; }
    return
  fi
  dup=$(printf '%s\n' "$PVE_IP" "$GATEWAY" "$NGINX_IP" "$DEFGUARD_IP" | sort | uniq -d)
  [ -n "$dup" ] && { printf '  %s IP repetida: %s\n' "$KO" "$dup"; ISSUES=1; }
  [ "$NGINX_VMID" = "$DEFGUARD_VMID" ] && { printf '  %s nginx y Defguard tienen el mismo ID\n' "$KO"; ISSUES=1; }
  vnet="${VPN_CIDR%/*}"; vp="${VPN_CIDR#*/}"; small=$PREFIX
  [ "$vp" -lt "$small" ] && small=$vp
  if [ "$(net_of "$vnet" "$small")" = "$(net_of "$PVE_IP" "$small")" ]; then
    printf '  %s La VPN (%s) se solapa con tu LAN (%s/%s)\n' "$KO" "$VPN_CIDR" "$lan" "$PREFIX"; ISSUES=1
  fi
}

derive() {
  local d="$DOMAIN"
  ENROLL_DOMAIN="$ENROLL_SUB.$d"; PANEL_DOMAIN="$PANEL_SUB.$d"; VPN_DOMAIN="$VPN_SUB.$d"
  LAN_CIDR="$(net_of "$PVE_IP" "$PREFIX")/$PREFIX"
  # answer.toml: con "auto" va un marcador que elegir-disco.sh cambia por la MAC
  # de la tarjeta con cable al instalar
  if [ "$MAC" = auto ] || [ -z "$MAC" ]; then MAC_FILTER="PVEBOOTSTRAP-NIC"; else MAC_FILTER="$MAC"; fi
  # answer.toml: con max/min va un marcador que elegir-disco.sh cambia por el disco real al instalar
  case "$DISK" in
    max) DISK_ANSWER="PVEBOOTSTRAP-MAX"; DISK_TXT="el mayor (automático)" ;;
    min) DISK_ANSWER="PVEBOOTSTRAP-MIN"; DISK_TXT="el menor (automático)" ;;
    *)   DISK_ANSWER="$DISK"; DISK_TXT="$DISK" ;;
  esac
  GEN_DATE=$(date '+%Y-%m-%d %H:%M')
  set_server
  if [ "$TIPO" = nodo ]; then
    PRINCIPAL_ID=$(env_id "$CLUSTER"); [ -n "$PRINCIPAL_ID" ] || PRINCIPAL_ID="$CLUSTER"
    TIPO_TXT="nodo del cluster de $PRINCIPAL_ID"
  else
    PRINCIPAL_ID="$SRV_ID"; TIPO_TXT="independiente"
  fi
}
