# shellcheck shell=bash
# =============================================================================
#  lib/validar.sh — Validaciones de cada dato y cálculos de red
#  Lo carga pve-bootstrap.sh; no se ejecuta solo.
# =============================================================================

VMSG=""
v_ip() {
  local re='^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$' o
  VMSG="IP no válida (ej. 192.168.1.200)"
  [[ $1 =~ $re ]] || return 1
  for o in "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}"; do
    [ "$o" -le 255 ] || return 1
  done
}
v_prefix() { VMSG="Escribe un número entre 8 y 30 (lo normal es 24)"; case "$1" in ''|*[!0-9]*) return 1;; esac; [ "$1" -ge 8 ] && [ "$1" -le 30 ]; }
v_port()   { VMSG="Puerto entre 1 y 65535"; case "$1" in ''|*[!0-9]*) return 1;; esac; [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }
v_vmid()   { VMSG="ID entre 100 y 999999"; case "$1" in ''|*[!0-9]*) return 1;; esac; [ "$1" -ge 100 ] && [ "$1" -le 999999 ]; }
v_email()  { local re='^[^@[:space:]]+@[^@[:space:]]+\.[A-Za-z]{2,}$'; VMSG="Email no válido"; [[ $1 =~ $re ]]; }
v_domain() { local re='^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,}$'; VMSG="Dominio no válido (ej. midominio.com)"; [[ $1 =~ $re ]]; }
v_label()  { local re='^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$'; VMSG="Solo letras, números y guiones (ej. pve01)"; [[ $1 =~ $re ]]; }
v_word()   { local re='^[A-Za-z0-9._-]+$'; VMSG="Solo letras, números, puntos y guiones"; [[ $1 =~ $re ]]; }
v_user()   { local re='^[a-z_][a-z0-9_-]{0,31}$'; VMSG="Usuario Linux: minúsculas, números, - y _ (ej. admin)"; [[ $1 =~ $re ]]; }
v_tz()     {
  local re='^[A-Za-z_]+(/[A-Za-z0-9_+-]+)*$'; VMSG="Zona horaria no válida (ej. Europe/Madrid o UTC)"; [[ $1 =~ $re ]] || return 1
  # Si este equipo tiene la base de zonas horarias, compruebo que exista (detecta erratas)
  if [ -d /usr/share/zoneinfo ] && [ ! -f "/usr/share/zoneinfo/$1" ]; then
    VMSG="Zona horaria desconocida (ej. Europe/Madrid, America/Mexico_City, UTC)"; return 1
  fi
}
# Teclados que acepta el answer.toml de Proxmox (lista del propio instalador)
PVE_KEYBOARDS="de de-ch dk en-gb en-us es fi fr fr-be fr-ca fr-ch hu is it jp lt mk nl no pl pt pt-br se si tr"
lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }
v_keyboard() {
  local k; k=$(lower "$1")
  VMSG="Teclado no válido. Opciones: $PVE_KEYBOARDS"
  [ "$k" = en ] && VMSG="\"en\" no existe: usa en-us (EE. UU.) o en-gb (Reino Unido)"
  case "$k" in ''|*[!a-z-]*) return 1 ;; esac
  case " $PVE_KEYBOARDS " in *" $k "*) return 0 ;; esac
  return 1
}
v_country() {
  local c; c=$(lower "$1")
  VMSG="Código de país de 2 letras (ej. es, mx, ar, us)"
  [ "$c" = uk ] && { VMSG="El código de Reino Unido es gb, no uk"; return 1; }
  case "$c" in [a-z][a-z]) return 0 ;; esac
  return 1
}
v_cidr()   { VMSG="Rango no válido (ej. 10.10.0.0/24)"; local ip="${1%/*}" p="${1#*/}"; [ "$ip" != "$1" ] && v_ip "$ip" && v_prefix "$p" || { VMSG="Rango no válido (ej. 10.10.0.0/24)"; return 1; }; }
v_mac()    { local m; m=$(norm_mac "$1"); local re='^[0-9a-f]{12}$'; VMSG="MAC no válida (ej. 3c:ec:ef:12:34:56)"; [[ $m =~ $re ]]; }
v_mac_auto() { [ "$1" = auto ] && return 0; v_mac "$1"; }
v_disk()   { local d="${1#/dev/}" re='^(sd[a-z]+|vd[a-z]+|xvd[a-z]+|hd[a-z]+|nvme[0-9]+n[0-9]+|mmcblk[0-9]+)$'; VMSG="Nombre de disco no válido (ej. sda, nvme0n1)"; [[ $d =~ $re ]]; }
v_sshkey() { local re='^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) [A-Za-z0-9+/]+={0,3}( .*)?$'; VMSG="No parece una clave pública SSH (debe empezar por ssh-ed25519 AAAA...)"; [[ $1 =~ $re ]]; }
# DISK: nombre (sda, nvme0n1) o max / min
norm_disk() {
  case "$1" in
    max|MAX) echo max ;;
    min|MIN) echo min ;;
    *) printf '%s' "${1#/dev/}" ;;
  esac
}
v_disk_sel() { local d; d=$(norm_disk "$1"); [ "$d" = max ] || [ "$d" = min ] && return 0; v_disk "$d" || { VMSG="Escribe un disco (sda, nvme0n1) o max / min"; return 1; }; }
v_extra()  { VMSG="Escribe all (todos los demás discos) o déjalo vacío"; case "$1" in ''|all|ALL|no) return 0 ;; esac; return 1; }
v_path()   { VMSG="Escribe una ruta"; [ -n "$1" ]; }
v_tipo() { VMSG="Escribe independiente o nodo"; case "$1" in independiente|nodo) return 0 ;; esac; return 1; }
v_num2() { local re='^[0-9][0-9]$'; VMSG="Número de 2 cifras del servidor al que se une (01 = pve-bootstrap.env)"; [[ $1 =~ $re ]]; }

norm_mac() { printf '%s' "$1" | tr 'A-F' 'a-f' | sed 's/[-:. ]//g'; }

ip_to_int() { local a b c d; IFS=. read -r a b c d <<EOF
$1
EOF
  echo $(( (a << 24) + (b << 16) + (c << 8) + d )); }
int_to_ip() { echo "$(( ($1 >> 24) & 255 )).$(( ($1 >> 16) & 255 )).$(( ($1 >> 8) & 255 )).$(( $1 & 255 ))"; }
mask_int()  { echo $(( (0xFFFFFFFF << (32 - $1)) & 0xFFFFFFFF )); }
net_of()    { int_to_ip $(( $(ip_to_int "$1") & $(mask_int "$2") )); }
first3()    { printf '%s' "${1%.*}"; }
