#!/usr/bin/env bash
# =============================================================================
#  pve-bootstrap.sh — Proxmox + Defguard instalados desde una sola ISO
#
#  1. Configurar        crea la carpeta ./infra con tus datos
#  2. Crear la ISO      descarga Proxmox y mete dentro el primer arranque
#  3. Preparar mi PC    Terraform, Ansible y clave SSH
#  4. Traer datos       copia /root/INSTALACION-DATOS.md del servidor a privado/
#
#  Funciona en Linux, macOS (bash 3.2) y Windows (Git Bash o WSL).
#  No usa sudo sin preguntarte y solo escribe en ./infra (y en ~/.ssh si le
#  pides crear la clave o añadir los accesos).
#
#  Uso:  bash pve-bootstrap.sh [--config pve-bootstrap.env] [--auto] [--simple] [--no-color]
#
#  Licencia MIT. https://github.com/<tu-usuario>/pve-bootstrap
# =============================================================================

VERSION="2.0"
shopt -u patsub_replacement 2>/dev/null || true

MODE=""
SIMPLE="${PVE_BOOTSTRAP_SIMPLE:-0}"
CONFIG_ARG=""
SOLO_CONFIG=0
while [ $# -gt 0 ]; do
  arg="$1"; shift
  case "$arg" in
    --config)   CONFIG_ARG="${1:-}"; shift
                [ -n "$CONFIG_ARG" ] || { echo "--config necesita un archivo"; exit 1; } ;;
    --config=*) CONFIG_ARG="${arg#--config=}" ;;
    --solo-config) SOLO_CONFIG=1 ;;
    --auto)     MODE="auto" ;;
    --simple)   SIMPLE=1 ;;
    --no-color) NO_COLOR=1 ;;
    -h|--help)
      cat <<'EOF'
pve-bootstrap.sh — Proxmox + Defguard instalados desde una sola ISO

  --config F  valida el archivo F, genera la carpeta infra y crea la ISO
              (copia pve-bootstrap.env.example a pve-bootstrap.env y rellénalo)
  --solo-config  como --config (o con ./pve-bootstrap.env), pero solo genera
              la carpeta infra, sin crear la ISO
  --auto      en "Configurar", valores típicos; solo pregunta lo imprescindible
  --simple    menús con números en vez de flechas (útil en Windows)
  --no-color  sin colores (también con NO_COLOR=1)

Todo se guarda en ./infra. Lo privado (certificados, ISOs, contraseñas,
datos del servidor) va en ./infra/privado, que está en .gitignore.
EOF
      exit 0 ;;
    *) printf 'Opción desconocida: %s (usa --help)\n' "$arg"; exit 1 ;;
  esac
done
[ -t 0 ] || SIMPLE=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TPL_DIR="$SCRIPT_DIR/templates"
CFG_FILE="$(pwd)/pve-bootstrap.env"
[ -n "$CONFIG_ARG" ] && case "$CONFIG_ARG" in /*) CFG_FILE="$CONFIG_ARG" ;; *) CFG_FILE="$(pwd)/$CONFIG_ARG" ;; esac
HL_DIR="$(pwd)/infra"
PRIV="$HL_DIR/privado"

# --- Paleta ------------------------------------------------------------------
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  G=$'\033[32m'; R=$'\033[31m'; Y=$'\033[33m'; B=$'\033[1m'; D=$'\033[2m'; N=$'\033[0m'
  TTY=1
else
  G=""; R=""; Y=""; B=""; D=""; N=""
  TTY=0
fi
OK="${G}✓${N}"; KO="${R}✗${N}"; WARN="${Y}!${N}"

cols=$(tput cols 2>/dev/null || echo 72)
case "$cols" in ''|*[!0-9]*) cols=72 ;; esac
[ "$cols" -gt 72 ] && cols=72
LINE=$(printf '%*s' "$cols" '' | sed 's/ /─/g')

TMPDIR_HL=""
ALT=0
# Pantalla alternativa (como vim o less): al redibujar no se acumulan copias en el historial
alt_on()  { [ "$TTY" = 1 ] && [ "$SIMPLE" != 1 ] && [ "$ALT" = 0 ] && { printf '\033[?1049h\033[H'; ALT=1; }; }
alt_off() { [ "$ALT" = 1 ] && { printf '\033[?1049l'; ALT=0; }; }
cleanup() {
  [ "$TTY" = 1 ] && printf '\033[?25h'
  alt_off
  [ -n "$TMPDIR_HL" ] && rm -rf "$TMPDIR_HL"
}
trap cleanup EXIT
trap 'alt_off; printf "\n%s Cancelado.\n" "$KO"; exit 130' INT

die() { [ "$TTY" = 1 ] && printf '\033[?25h'; alt_off; printf '\n%s %s\n' "$KO" "$1"; exit 1; }

# Lee una línea; si se acaba la entrada, sale en vez de quedarse en bucle
readline() { IFS= read -r "$1" || die "Entrada cerrada. Saliendo."; }

# --- Sistema y herramientas --------------------------------------------------
detect_os() {
  case "$(uname -s 2>/dev/null)" in
    Darwin) OS_KIND="mac";   OS_NAME="macOS $(sw_vers -productVersion 2>/dev/null)" ;;
    Linux)
      if grep -qi microsoft /proc/version 2>/dev/null; then OS_KIND="wsl"; else OS_KIND="linux"; fi
      OS_NAME=$( . /etc/os-release 2>/dev/null && printf '%s' "${PRETTY_NAME:-Linux}" )
      [ -z "$OS_NAME" ] && OS_NAME="Linux"
      [ "$OS_KIND" = wsl ] && OS_NAME="$OS_NAME (WSL)" ;;
    MINGW*|MSYS*)  OS_KIND="win"; OS_NAME="Windows (Git Bash)" ;;
    CYGWIN*)       OS_KIND="win"; OS_NAME="Windows (Cygwin)" ;;
    *)             OS_KIND="other"; OS_NAME="$(uname -s 2>/dev/null)" ;;
  esac
  BASH_SHORT="${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"
}

PY=""
find_python() {
  for p in python3 python; do
    if command -v "$p" >/dev/null 2>&1 && "$p" -c 'import sys; sys.exit(0 if sys.version_info[0]==3 else 1)' 2>/dev/null; then
      PY="$p"; return 0
    fi
  done
  return 1
}

PACKER=""
check_tools() {
  TOOLS_OK=1
  HAS_SSHKEYGEN=0; HAS_OPENSSL=0
  command -v ssh-keygen >/dev/null 2>&1 && HAS_SSHKEYGEN=1
  command -v openssl    >/dev/null 2>&1 && HAS_OPENSSL=1
  find_python
  if command -v zip >/dev/null 2>&1; then PACKER="zip"
  elif [ "$OS_KIND" = win ] && command -v powershell.exe >/dev/null 2>&1; then PACKER="powershell"
  elif [ -n "$PY" ]; then PACKER="python"
  elif command -v tar >/dev/null 2>&1; then PACKER="tar"
  else PACKER=""; fi
  [ "$HAS_SSHKEYGEN" = 1 ] && [ "$HAS_OPENSSL" = 1 ] && [ "$PACKER" = zip ] || TOOLS_OK=0
}

show_tools() {
  printf '\n  %sHerramientas%s\n' "$B" "$N"
  if [ "$HAS_SSHKEYGEN" = 1 ]; then printf '  %s ssh-keygen\n' "$OK"
  else printf '  %s ssh-keygen  %sno podré crear la clave SSH por ti%s\n' "$WARN" "$D" "$N"; fi
  if [ "$HAS_OPENSSL" = 1 ]; then printf '  %s openssl\n' "$OK"
  else printf '  %s openssl     %sel hash de root quedará PENDIENTE%s\n' "$WARN" "$D" "$N"; fi
  case "$PACKER" in
    zip)        printf '  %s zip\n' "$OK" ;;
    powershell) printf '  %s zip         %sno está; usaré PowerShell para el .zip%s\n' "$WARN" "$D" "$N" ;;
    python)     printf '  %s zip         %sno está; usaré Python para el .zip%s\n' "$WARN" "$D" "$N" ;;
    tar)        printf '  %s zip         %sno está; generaré un .tar.gz%s\n' "$WARN" "$D" "$N" ;;
    *)          die "No encuentro zip, PowerShell, Python ni tar para empaquetar el resultado." ;;
  esac
  if [ "$PACKER" != zip ]; then
    case "$OS_KIND" in
      mac)   printf '    %spara tener zip: viene con macOS; revisa tu PATH%s\n' "$D" "$N" ;;
      linux|wsl) printf '    %spara tener zip: sudo apt install zip  (o dnf / pacman)%s\n' "$D" "$N" ;;
      win)   printf '    %sGit Bash no trae zip; no pasa nada, uso la alternativa%s\n' "$D" "$N" ;;
    esac
  fi
}

# --- Interfaz ------------------------------------------------------------------
SECTIONS="configurar · iso · mi pc · datos"
CONFIG_SECTIONS="red servidor servicios dominios vpn usuario"
CUR_SECTION=""

clear_screen() { [ "$TTY" = 1 ] && printf '\033[H\033[2J'; }

header() {
  clear_screen
  local tools_txt="herramientas OK"
  [ "$TOOLS_OK" = 1 ] || tools_txt="con avisos"
  local left="pve-bootstrap  Proxmox + Defguard + Terraform"
  local right="v$VERSION"
  local pad=$(( cols - ${#left} - ${#right} ))
  [ "$pad" -lt 1 ] && pad=1
  printf '%s%spve-bootstrap%s  Proxmox + Defguard + Terraform%*s%s%s%s\n' \
    "$G" "$B" "$N" "$pad" '' "$D" "$right" "$N"
  printf '%s●%s %s · bash %s · %s\n' "$G" "$N" "$OS_NAME" "$BASH_SHORT" "$tools_txt"
  printf '%s%s%s\n' "$G" "$LINE" "$N"
  local s out="" sep="" list="$SECTIONS"
  [ -n "$CUR_SECTION" ] && list="$CONFIG_SECTIONS"
  [ -z "$CUR_SECTION" ] && { printf '%s%s%s\n\n' "$D" "$SECTIONS" "$N"; return; }
  for s in $list; do
    if [ "$s" = "$CUR_SECTION" ]; then out="$out$sep${N}${Y}${B}$s${N}${D}"
    else out="$out$sep$s"; fi
    sep=" · "
  done
  printf '%s%s%s\n\n' "$D" "$out" "$N"
}

# menu "pregunta" "Etiqueta|descripción" ...   -> MENU_RESULT (índice desde 0)
menu() {
  local q="$1"; shift
  local n=$# i sel=0 key rest w=0 lbl
  local opts=("$@")
  for i in "${opts[@]}"; do lbl="${i%%|*}"; [ ${#lbl} -gt $w ] && w=${#lbl}; done

  if [ "$SIMPLE" = 1 ]; then
    printf '%s?%s %s%s%s\n' "$G" "$N" "$B" "$q" "$N"
    for ((i = 0; i < n; i++)); do
      printf '  %s%d)%s %s  %s%s%s\n' "$Y" $((i + 1)) "$N" "$(pad "${opts[$i]%%|*}" "$w")" "$D" "${opts[$i]#*|}" "$N"
    done
    while :; do
      printf '%s❯%s Número: ' "$Y" "$N"
      readline key
      case "$key" in
        ''|*[!0-9]*) ;;
        *) if [ "$key" -ge 1 ] && [ "$key" -le "$n" ]; then MENU_RESULT=$((key - 1)); return; fi ;;
      esac
      printf '  %s Escribe un número del 1 al %d\n' "$KO" "$n"
    done
  fi

  # El menú se redibuja subiendo el cursor n líneas. Para que eso funcione, cada opción
  # tiene que ocupar exactamente UNA línea: si alguna se parte en dos, o el menú no cabe
  # a lo alto, el cursor no vuelve al principio y el menú se va repitiendo hacia abajo.
  term_size
  if [ $((n + 2)) -gt "$TERM_ROWS" ]; then
    # No cabe a lo alto: menú con números (no se redibuja, no se puede descuadrar)
    SIMPLE=1 menu "$q" "${opts[@]}"; return
  fi
  local labels=() descs=() rows0="$TERM_ROWS" cols0="$TERM_COLS" rc
  _fit() {
    # Recorta etiqueta y descripción para que cada línea quepa en cols-1 caracteres
    local avail=$((TERM_COLS - 1)) lw="$w" dmax
    # 2 del "❯ " delante + 2 de separación detrás (se imprimen aunque no haya descripción)
    [ $((2 + lw + 2)) -gt "$avail" ] && lw=$((avail - 4))
    [ "$lw" -lt 1 ] && lw=1
    dmax=$((avail - 2 - lw - 2))
    for ((i = 0; i < n; i++)); do
      labels[$i]=$(pad "$(cut_chars "${opts[$i]%%|*}" "$lw")" "$lw")
      if [ "$dmax" -ge 4 ]; then descs[$i]=$(cut_chars "${opts[$i]#*|}" "$dmax"); else descs[$i]=""; fi
    done
  }
  _start() {
    printf '%s?%s %s%s%s  %s↑↓ mover · enter elegir%s\n' "$G" "$N" "$B" "$q" "$N" "$D" "$N"
    printf '\033[?25l'
    _fit
    # Reservo las líneas del menú ANTES de dibujar: si el terminal tiene que desplazarse,
    # lo hace ahora, y al redibujar el cursor siempre puede volver al principio del menú
    for ((i = 0; i < n; i++)); do printf '\n'; done
    printf '\033[%dA' "$n"
  }
  _draw() {
    for ((i = 0; i < n; i++)); do
      if [ $i -eq $sel ]; then
        printf '\r\033[2K%s❯ %s%s%s  %s%s%s\n' "$Y" "$B" "${labels[$i]}" "$N" "$G" "${descs[$i]}" "$N"
      else
        printf '\r\033[2K  %s  %s%s%s\n' "${labels[$i]}" "$D" "${descs[$i]}" "$N"
      fi
    done
  }
  _redraw() {
    # Si el terminal cambió de tamaño, lo que había en pantalla puede haberse recolocado
    # y ya no sé dónde empieza el menú: limpio y lo dibujo de nuevo arriba del todo
    term_size
    if [ "$TERM_ROWS" != "$rows0" ] || [ "$TERM_COLS" != "$cols0" ]; then
      rows0="$TERM_ROWS"; cols0="$TERM_COLS"
      if [ $((n + 2)) -gt "$TERM_ROWS" ]; then
        printf '\033[H\033[2J\033[?25h'; SIMPLE=1 menu "$q" "${opts[@]}"; return 1
      fi
      printf '\033[H\033[2J'; _start
    else
      printf '\033[%dA' "$n"
    fi
    _draw
  }
  _start
  _draw
  while :; do
    # bash 4+: espera como mucho 1 s para notar cambios de tamaño sin pulsar nada.
    # bash 3.2 no distingue el timeout del fin de entrada, así que ahí espera a una tecla.
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
      IFS= read -rsn1 -t 1 key; rc=$?
      if [ "$rc" -gt 128 ]; then _redraw || return 0; continue; fi
      [ "$rc" = 0 ] || die "Entrada cerrada. Saliendo."
    else
      IFS= read -rsn1 key || die "Entrada cerrada. Saliendo."
    fi
    case "$key" in
      $'\033')
        IFS= read -rsn2 -t 1 rest
        case "$rest" in
          '[A'|'OA') sel=$(( (sel - 1 + n) % n )) ;;
          '[B'|'OB') sel=$(( (sel + 1) % n )) ;;
        esac ;;
      k) sel=$(( (sel - 1 + n) % n )) ;;
      j) sel=$(( (sel + 1) % n )) ;;
      [1-9]) if [ "$key" -le "$n" ]; then sel=$((key - 1)); _redraw || return 0; break; fi ;;
      '') break ;;
    esac
    _redraw || return 0
  done
  printf '\033[?25h'
  MENU_RESULT=$sel
}

# --- Validaciones ----------------------------------------------------------------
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

# Rellena con espacios contando caracteres (no bytes), para que ñ y tildes no descuadren
# (cuenta caracteres sin depender del locale: descarta los bytes de continuación UTF-8)
pad() {
  local len; len=$(printf '%s' "$1" | LC_ALL=C tr -d '\200-\277' | wc -c)
  local n=$(( $2 - len )); [ "$n" -lt 0 ] && n=0
  printf '%s%*s' "$1" "$n" ''
}

# Tamaño real del terminal → TERM_ROWS y TERM_COLS.
# Ojo: $(tput cols) no ve el terminal (su salida va a un pipe) y devuelve 80 aunque sea más estrecho
term_size() {
  local s; s=$(stty size </dev/tty 2>/dev/null)
  TERM_ROWS="${s% *}"; TERM_COLS="${s#* }"
  case "$TERM_ROWS" in ''|*[!0-9]*|0) TERM_ROWS=24 ;; esac
  case "$TERM_COLS" in ''|*[!0-9]*|0) TERM_COLS=80 ;; esac
}

# Recorta a como mucho $2 caracteres (no bytes) y pone … si sobra; no depende del locale
cut_chars() {
  local len; len=$(printf '%s' "$1" | LC_ALL=C tr -d '\200-\277' | wc -c)
  if [ "$len" -le "$2" ]; then printf '%s' "$1"; return; fi
  [ "$2" -lt 1 ] && return
  ( LC_ALL=C; s="$1"; out=""; c=0; i=0
    while [ "$i" -lt "${#s}" ]; do
      b="${s:$i:1}"
      case "$b" in [$'\200'-$'\277']) ;; *) c=$((c + 1)); [ "$c" -ge "$2" ] && break ;; esac
      out="$out$b"; i=$((i + 1))
    done
    printf '%s…' "$out" )
}

norm_mac() { printf '%s' "$1" | tr 'A-F' 'a-f' | sed 's/[-:. ]//g'; }

ip_to_int() { local a b c d; IFS=. read -r a b c d <<EOF
$1
EOF
  echo $(( (a << 24) + (b << 16) + (c << 8) + d )); }
int_to_ip() { echo "$(( ($1 >> 24) & 255 )).$(( ($1 >> 16) & 255 )).$(( ($1 >> 8) & 255 )).$(( $1 & 255 ))"; }
mask_int()  { echo $(( (0xFFFFFFFF << (32 - $1)) & 0xFFFFFFFF )); }
net_of()    { int_to_ip $(( $(ip_to_int "$1") & $(mask_int "$2") )); }
first3()    { printf '%s' "${1%.*}"; }

# --- Preguntas -------------------------------------------------------------------
# ask VAR "Pregunta" "defecto" validador [siempre_preguntar] [permite_vacío]
ask() {
  local var="$1" q="$2" def="$3" val="$4" must="${5:-0}" blank="${6:-0}" ans
  [ "$def" = "PENDIENTE" ] && def=""
  if [ "$MODE" = auto ] && [ "$must" != 1 ] && [ -n "$def" ]; then
    printf -v "$var" '%s' "$def"
    printf '  %s %s %s%s%s\n' "$OK" "$(pad "$q" 36)" "$D" "$def" "$N"
    return
  fi
  while :; do
    if [ -n "$def" ]; then printf '%s?%s %s %s(%s)%s ' "$G" "$N" "$q" "$D" "$def" "$N"
    elif [ "$blank" = 1 ]; then printf '%s?%s %s %s(vacío = PENDIENTE)%s ' "$G" "$N" "$q" "$D" "$N"
    else printf '%s?%s %s ' "$G" "$N" "$q"; fi
    readline ans
    ans="${ans#"${ans%%[![:space:]]*}"}"; ans="${ans%"${ans##*[![:space:]]}"}"   # quitar espacios
    [ -z "$ans" ] && ans="$def"
    if [ -z "$ans" ]; then
      if [ "$blank" = 1 ]; then
        printf -v "$var" '%s' "PENDIENTE"
        printf '  %s %s queda %sPENDIENTE%s\n' "$WARN" "$q" "$Y" "$N"
        return
      fi
      printf '  %s Este dato es obligatorio\n' "$KO"; continue
    fi
    if "$val" "$ans"; then
      printf -v "$var" '%s' "$ans"
      return
    fi
    printf '  %s %s\n' "$KO" "$VMSG"
  done
}

# --- Secciones -------------------------------------------------------------------
sec_red() {
  CUR_SECTION="red"; header
  printf '  %sRed local del servidor%s  %s1/6%s\n\n' "$B" "$N" "$D" "$N"
  ask PVE_IP  "IP del host Proxmox"          "$PVE_IP"  v_ip
  ask PREFIX  "Máscara (24 = 255.255.255.0)" "$PREFIX"  v_prefix
  [ -z "$GATEWAY" ] && GATEWAY="$(first3 "$PVE_IP").1"
  ask GATEWAY "Gateway (IP del router)"      "$GATEWAY" v_ip
  ask DNS     "Servidor DNS"                 "$DNS"     v_ip
}

sec_servidor() {
  CUR_SECTION="servidor"; header
  printf '  %sServidor%s  %s2/6%s\n\n' "$B" "$N" "$D" "$N"
  ask NODE_NAME "Nombre del nodo"           "$NODE_NAME" v_label
  printf '  %s El disco se %sBORRA ENTERO%s al instalar. Míralo en el servidor con: lsblk\n' "$WARN" "$Y" "$N"
  printf '    %smax = el disco más grande · min = el más pequeño (se elige solo al instalar, sin contar USB)%s\n' "$D" "$N"
  ask DISK      "Disco de instalación"      "$DISK"      v_disk_sel 1 1
  [ "$DISK" != PENDIENTE ] && DISK=$(norm_disk "$DISK")
  printf '  %s La MAC sale en el servidor con: ip link  (auto = la tarjeta con el cable conectado)\n' "$WARN"
  [ -z "$MAC" ] || [ "$MAC" = PENDIENTE ] && MAC="auto"
  ask MAC       "MAC de la tarjeta de red"  "$MAC"       v_mac_auto 1
  [ "$MAC" != auto ] && MAC=$(norm_mac "$MAC")
  ask KEYBOARD  "Teclado de la consola"     "$KEYBOARD"  v_keyboard
  KEYBOARD=$(lower "$KEYBOARD")
  ask COUNTRY   "País (código de 2 letras)" "$COUNTRY"   v_country
  COUNTRY=$(lower "$COUNTRY")
  ask TIMEZONE  "Zona horaria"              "$TIMEZONE"  v_tz
  printf '  %s Otros discos internos: all = borrarlos y añadirlos como almacenamiento (datos1, datos2...)\n' "$WARN"
  printf '    %sno = no tocar ninguno. Nunca se toca el disco del sistema ni el pendrive.%s\n' "$D" "$N"
  local ex="${EXTRA_DISKS:-no}"
  ask ex        "Otros discos"              "$ex"        v_extra 1
  case "$ex" in all|ALL) EXTRA_DISKS="all" ;; *) EXTRA_DISKS="" ;; esac
}

sec_servicios() {
  CUR_SECTION="servicios"; header
  printf '  %sCT de nginx y VM de Defguard%s  %s3/6%s\n\n' "$B" "$N" "$D" "$N"
  printf '  %s Usa IPs fuera del rango DHCP de tu router\n' "$WARN"
  [ -z "$NGINX_IP" ]    && NGINX_IP="$(first3 "$PVE_IP").201"
  [ -z "$DEFGUARD_IP" ] && DEFGUARD_IP="$(first3 "$PVE_IP").202"
  ask NGINX_IP      "IP del CT de nginx"       "$NGINX_IP"      v_ip
  ask DEFGUARD_IP   "IP de la VM de Defguard"  "$DEFGUARD_IP"   v_ip
  ask NGINX_VMID    "ID del CT de nginx"       "$NGINX_VMID"    v_vmid
  ask DEFGUARD_VMID "ID de la VM de Defguard"  "$DEFGUARD_VMID" v_vmid
  ask DATASTORE     "Storage de discos"        "$DATASTORE"     v_word
  ask BRIDGE        "Bridge de red"            "$BRIDGE"        v_word
}

sec_dominios() {
  CUR_SECTION="dominios"; header
  printf '  %sDominios%s  %s4/6%s\n\n' "$B" "$N" "$D" "$N"
  ask DOMAIN     "Tu dominio"                           "$DOMAIN"     v_domain 1 1
  ask ENROLL_SUB "Subdominio del enrollment (público)"  "$ENROLL_SUB" v_label
  ask PANEL_SUB  "Subdominio del panel (solo LAN/VPN)"  "$PANEL_SUB"  v_label
  ask VPN_SUB    "Subdominio del endpoint VPN"          "$VPN_SUB"    v_label
}

sec_vpn() {
  CUR_SECTION="vpn"; header
  printf '  %sVPN (WireGuard)%s  %s5/6%s\n\n' "$B" "$N" "$D" "$N"
  ask VPN_CIDR "Rango de la VPN"      "$VPN_CIDR" v_cidr
  VPN_CIDR="$(net_of "${VPN_CIDR%/*}" "${VPN_CIDR#*/}")/${VPN_CIDR#*/}"
  ask WG_PORT  "Puerto UDP WireGuard" "$WG_PORT"  v_port
}

sec_usuario() {
  CUR_SECTION="usuario"; header
  printf '  %sUsuario, SSH y certificados%s  %s6/6%s\n\n' "$B" "$N" "$D" "$N"
  ask ADMIN_USER  "Usuario no-root"  "$ADMIN_USER"  v_user
  ask ADMIN_EMAIL "Email del admin"  "$ADMIN_EMAIL" v_email 1 1
  if [ -z "$SSH_PUB_PATH" ]; then
    SSH_PUB_PATH="~/.ssh/id_ed25519.pub"
    [ ! -f "$HOME/.ssh/id_ed25519.pub" ] && [ -f "$HOME/.ssh/id_rsa.pub" ] && SSH_PUB_PATH="~/.ssh/id_rsa.pub"
  fi
  ask SSH_PUB_PATH "Ruta de la clave SSH pública" "$SSH_PUB_PATH" v_path
  check_ssh_key
}

expand_path() { case "$1" in "~"/*) printf '%s' "$HOME/${1#\~/}" ;; *) printf '%s' "$1" ;; esac; }

check_ssh_key() {
  # 1. Ya viene puesta (pve-bootstrap.env o pegada antes)
  if [ -n "$SSH_PUB_KEY" ] && [ "$SSH_PUB_KEY" != PENDIENTE ] && v_sshkey "$SSH_PUB_KEY"; then
    printf '  %s Clave SSH: %s%s…%s\n' "$OK" "$D" "$(printf '%s' "$SSH_PUB_KEY" | cut -c1-40)" "$N"; return
  fi
  local real; real=$(expand_path "$SSH_PUB_PATH")
  while [ ! -f "$real" ]; do
    # 2. Agente SSH (1Password, llavero...)
    if agent_key; then
      printf '  %s Clave del agente SSH: %s%s…%s\n' "$OK" "$D" "$(printf '%s' "$SSH_PUB_KEY" | cut -c1-40)" "$N"; return
    fi
    printf '  %s No existe %s\n' "$WARN" "$SSH_PUB_PATH"
    local opts=("Pegar la clave pública|ssh-ed25519 AAAA... (de 1Password, por ejemplo)")
    [ "$HAS_SSHKEYGEN" = 1 ] && opts+=("Crear clave ahora|ssh-keygen ed25519, te pedirá una frase de paso")
    opts+=("Usar otra ruta|ya tengo una clave en otro sitio" "Dejar PENDIENTE|la pongo después a mano")
    menu "¿Qué hago?" "${opts[@]}"
    case "${opts[$MENU_RESULT]%%|*}" in
      "Pegar la clave pública")
        local m="$MODE"; MODE="guided"
        ask SSH_PUB_KEY "Clave pública" "" v_sshkey
        MODE="$m"; return ;;
      "Crear clave ahora")
        local priv="${real%.pub}"
        mkdir -p "$(dirname "$priv")" && chmod 700 "$(dirname "$priv")"
        local comment="$ADMIN_EMAIL"; [ "$comment" = PENDIENTE ] && comment="$ADMIN_USER@pve-bootstrap"
        ssh-keygen -t ed25519 -C "$comment" -f "$priv" || printf '  %s ssh-keygen falló\n' "$KO" ;;
      "Usar otra ruta")
        local m="$MODE"; MODE="guided"
        ask SSH_PUB_PATH "Ruta de la clave .pub" "" v_path
        MODE="$m"; real=$(expand_path "$SSH_PUB_PATH") ;;
      *) SSH_PUB_KEY="PENDIENTE"; return ;;
    esac
  done
  SSH_PUB_KEY=$(head -n 1 "$real" | tr -d '\r')
  printf '  %s Clave SSH: %s%s…%s\n' "$OK" "$D" "$(printf '%s' "$SSH_PUB_KEY" | cut -c1-40)" "$N"
}


# --- Herramientas (versión 2) ----------------------------------------------------
has() { command -v "$1" >/dev/null 2>&1; }

check_tools() {
  HAS_SSHKEYGEN=0; has ssh-keygen && HAS_SSHKEYGEN=1
  HAS_OPENSSL=0;   has openssl && HAS_OPENSSL=1
  find_python
  if has zip; then PACKER="zip"
  elif [ "$OS_KIND" = win ] && has powershell.exe; then PACKER="powershell"
  elif [ -n "$PY" ]; then PACKER="python"
  elif has tar; then PACKER="tar"
  else PACKER=""; fi
  TOOLS_OK=1
  [ "$HAS_SSHKEYGEN" = 1 ] && has curl || TOOLS_OK=0
}

mark() { if [ "$2" = 1 ]; then printf '  %s %s\n' "$OK" "$1"; else printf '  %s %s  %s%s%s\n' "$WARN" "$1" "$D" "$3" "$N"; fi; }

show_tools() {
  printf '  %sEstado%s\n' "$B" "$N"
  local c=0
  [ -f "$CFG_FILE" ] && [ -f "$HL_DIR/server/first-boot.sh" ] && c=1
  mark "Configuración (pve-bootstrap.env + infra/)" "$c" "aún no: empieza por Configurar"
  c=0; [ -f "$PRIV/certs/fullchain.pem" ] && [ -f "$PRIV/certs/privkey.pem" ] && c=1
  mark "Certificados en privado/certs" "$c" "opcional: sin ellos, autofirmado temporal"
  c=0; ls "$PRIV"/iso/proxmox-auto-*.iso >/dev/null 2>&1 && c=1
  mark "ISO automática" "$c" "aún no creada"
  c=0; [ -f "$PRIV/datos/proxmox_token" ] && c=1
  mark "Datos del servidor" "$c" "después de instalar"
  echo
}

pause() { printf '\n%sPulsa Enter para volver al menú%s ' "$D" "$N"; local x; readline x; }

# Repite un comando hasta que funcione o pase el tiempo, con un aviso que se actualiza.
#   wait_until SEGUNDOS_MAX CADA "mensaje" comando...
wait_until() {
  local max="$1" every="$2" msg="$3" t=0; shift 3
  while ! "$@" >/dev/null 2>&1; do
    if [ "$t" -ge "$max" ]; then printf '\r\033[2K'; return 1; fi
    printf '\r\033[2K  %s %s %s(%s s · Ctrl+C para cancelar)%s' "$WARN" "$msg" "$D" "$t" "$N"
    sleep "$every"; t=$((t + every))
  done
  [ "$t" -gt 0 ] && printf '\r\033[2K'
  return 0
}

# --- Valores por defecto -----------------------------------------------------------
PVE_IP="192.168.1.200"; PREFIX="24"; GATEWAY=""; DNS="1.1.1.1"
NODE_NAME="pve01"; DISK=""; MAC=""; EXTRA_DISKS=""; KEYBOARD="en-us"; COUNTRY="us"; TIMEZONE="UTC"
NGINX_IP=""; DEFGUARD_IP=""; NGINX_VMID="100"; DEFGUARD_VMID="110"; DATASTORE="local-lvm"; BRIDGE="vmbr0"
DOMAIN=""; ENROLL_SUB="enroll"; PANEL_SUB="defguard"; VPN_SUB="vpn"
VPN_CIDR="10.10.0.0/24"; WG_PORT="51820"
ADMIN_USER="admin"; ADMIN_EMAIL=""; SSH_PUB_PATH=""; SSH_PUB_KEY="PENDIENTE"

ENV_VARS="PVE_IP PREFIX GATEWAY DNS NODE_NAME DISK EXTRA_DISKS MAC KEYBOARD COUNTRY TIMEZONE NGINX_IP DEFGUARD_IP
NGINX_VMID DEFGUARD_VMID DATASTORE BRIDGE DOMAIN ENROLL_SUB PANEL_SUB VPN_SUB VPN_CIDR WG_PORT
ADMIN_USER ADMIN_EMAIL SSH_PUB_KEY SSH_PUB_PATH"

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

# Primera clave del agente SSH (1Password, llavero de macOS...)
agent_key() {
  has ssh-add || return 1
  local k; k=$(ssh-add -L 2>/dev/null | head -n 1)
  [ -n "$k" ] && v_sshkey "$k" || return 1
  SSH_PUB_KEY="$k"
}

# Clave pública sin preguntar: SSH_PUB_KEY > archivo SSH_PUB_PATH > agente SSH
load_ssh_key() {
  if [ -n "$SSH_PUB_KEY" ] && [ "$SSH_PUB_KEY" != PENDIENTE ]; then SSH_KEY_SRC="pve-bootstrap.env"; return; fi
  local real; real=$(expand_path "${SSH_PUB_PATH:-~/.ssh/id_ed25519.pub}")
  if [ -f "$real" ]; then SSH_PUB_KEY=$(head -n 1 "$real" | tr -d '\r'); SSH_KEY_SRC="$SSH_PUB_PATH"
  elif agent_key; then SSH_KEY_SRC="agente SSH"
  else SSH_PUB_KEY="PENDIENTE"; SSH_KEY_SRC=""; fi
}

# Carga pve-bootstrap.env sin ejecutarlo: solo CLAVE=valor con claves conocidas
load_env() {
  local f="${1:-$CFG_FILE}" line k v
  [ -f "$f" ] || return 1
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
  load_ssh_key
  return 0
}

save_env() {
  local f="$1"
  cat > "$f" <<EOF
# =============================================================================
#  pve-bootstrap.env — configuración de pve-bootstrap.sh
#  Generado el $GEN_DATE. Sin secretos (las contraseñas se generan en el servidor).
#  Úsalo así:  bash pve-bootstrap.sh --config pve-bootstrap.env
#  ⚠️  Tiene datos de tu red: no lo subas a un repo público.
# =============================================================================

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

# --- nginx y Defguard --------------------------------------------------------
NGINX_IP='$NGINX_IP'
DEFGUARD_IP='$DEFGUARD_IP'
NGINX_VMID='$NGINX_VMID'
DEFGUARD_VMID='$DEFGUARD_VMID'
DATASTORE='$DATASTORE'
BRIDGE='$BRIDGE'

# --- Dominios ----------------------------------------------------------------
DOMAIN='$DOMAIN'
ENROLL_SUB='$ENROLL_SUB'  # enrollment público  -> enroll.<dominio>
PANEL_SUB='$PANEL_SUB'    # panel solo LAN/VPN  -> defguard.<dominio>
VPN_SUB='$VPN_SUB'        # endpoint WireGuard  -> vpn.<dominio>

# --- VPN ---------------------------------------------------------------------
VPN_CIDR='$VPN_CIDR'      # no debe solaparse con tu LAN
WG_PORT='$WG_PORT'

# --- Usuario -----------------------------------------------------------------
ADMIN_USER='$ADMIN_USER'
ADMIN_EMAIL='$ADMIN_EMAIL'
# Clave pública SSH. Si está vacía se lee de SSH_PUB_PATH o, si no existe, del agente SSH (1Password)
SSH_PUB_KEY='$SSH_PUB_KEY'
SSH_PUB_PATH='$SSH_PUB_PATH'
EOF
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
  _chk PVE_IP v_ip; _chk PREFIX v_prefix; _chk GATEWAY v_ip; _chk DNS v_ip
  { [ -z "$MAC" ] || [ "$MAC" = PENDIENTE ]; } && MAC="auto"
  _chk NODE_NAME v_label; _chk DISK v_disk_sel 1; _chk MAC v_mac_auto
  [ "$MAC" = auto ] && printf '  %s MAC automática: se usará la tarjeta con el cable conectado (se detecta al instalar)\n' "$WARN"
  _chk KEYBOARD v_keyboard; _chk COUNTRY v_country; _chk TIMEZONE v_tz
  if v_extra "$EXTRA_DISKS"; then
    case "$EXTRA_DISKS" in all|ALL) EXTRA_DISKS="all"
      printf '  %s EXTRA_DISKS=all: se BORRARÁN los demás discos internos y se añadirán como almacenamiento\n' "$WARN" ;;
      *) EXTRA_DISKS="" ;; esac
  else
    printf '  %s EXTRA_DISKS=%s → %s\n' "$KO" "$EXTRA_DISKS" "$VMSG"; ERRS=1
  fi
  _chk NGINX_IP v_ip; _chk DEFGUARD_IP v_ip; _chk NGINX_VMID v_vmid; _chk DEFGUARD_VMID v_vmid
  _chk DATASTORE v_word; _chk BRIDGE v_word
  _chk DOMAIN v_domain 1; _chk ENROLL_SUB v_label; _chk PANEL_SUB v_label; _chk VPN_SUB v_label
  _chk VPN_CIDR v_cidr; _chk WG_PORT v_port
  _chk ADMIN_USER v_user; _chk ADMIN_EMAIL v_email 1
  if [ "$SSH_PUB_KEY" = PENDIENTE ]; then
    printf '  %s Sin clave SSH: ni SSH_PUB_KEY, ni %s, ni agente SSH (queda PENDIENTE)\n' "$WARN" "$SSH_PUB_PATH"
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
  VPN_CIDR="$(net_of "${VPN_CIDR%/*}" "${VPN_CIDR#*/}")/${VPN_CIDR#*/}"
  derive
  cross_check
  [ "$ISSUES" = 1 ] && ERRS=1
  [ "$ERRS" = 0 ]
}

run_section() { case "$1" in
  1) sec_red ;; 2) sec_servidor ;; 3) sec_servicios ;; 4) sec_dominios ;; 5) sec_vpn ;; 6) sec_usuario ;;
esac; }

cross_check() {
  ISSUES=0
  local lan m ip name dup vnet vp small
  lan=$(net_of "$PVE_IP" "$PREFIX"); m=$(mask_int "$PREFIX")
  for name in GATEWAY NGINX_IP DEFGUARD_IP; do
    ip="${!name}"
    if [ "$(( $(ip_to_int "$ip") & m ))" -ne "$(ip_to_int "$lan")" ]; then
      printf '  %s %s (%s) no está en la red %s/%s\n' "$KO" "$name" "$ip" "$lan" "$PREFIX"; ISSUES=1
    fi
  done
  dup=$(printf '%s\n' "$PVE_IP" "$GATEWAY" "$NGINX_IP" "$DEFGUARD_IP" | sort | uniq -d)
  [ -n "$dup" ] && { printf '  %s IP repetida: %s\n' "$KO" "$dup"; ISSUES=1; }
  [ "$NGINX_VMID" = "$DEFGUARD_VMID" ] && { printf '  %s nginx y Defguard tienen el mismo ID\n' "$KO"; ISSUES=1; }
  vnet="${VPN_CIDR%/*}"; vp="${VPN_CIDR#*/}"; small=$PREFIX
  [ "$vp" -lt "$small" ] && small=$vp
  if [ "$(net_of "$vnet" "$small")" = "$(net_of "$PVE_IP" "$small")" ]; then
    printf '  %s La VPN (%s) se solapa con tu LAN (%s/%s)\n' "$KO" "$VPN_CIDR" "$lan" "$PREFIX"; ISSUES=1
  fi
  LAN_CIDR="$lan/$PREFIX"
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
}

row() { local v="$2" c="$N"; [ "$v" = PENDIENTE ] && c="$Y"; printf '  %s %s%s%s\n' "$(pad "$1" 24)" "$c" "$v" "$N"; }

summary() {
  CUR_SECTION=""; header
  printf '  %sResumen%s\n\n' "$B" "$N"
  printf '  %sred%s\n' "$D" "$N"
  row "IP del host" "$PVE_IP/$PREFIX"; row "Gateway" "$GATEWAY"; row "DNS" "$DNS"
  printf '  %sservidor%s\n' "$D" "$N"
  row "Nodo" "$NODE_NAME"; row "Disco (se borra)" "${DISK_TXT:-$DISK}"; row "MAC" "$MAC"
  row "Otros discos" "$( [ "$EXTRA_DISKS" = all ] && echo 'todos: borrar y añadir (datos1, datos2...)' || echo 'no tocar')"
  row "Teclado / país" "$KEYBOARD / $COUNTRY"; row "Zona horaria" "$TIMEZONE"
  printf '  %sservicios%s\n' "$D" "$N"
  row "nginx" "CT $NGINX_VMID · $NGINX_IP"; row "Defguard" "VM $DEFGUARD_VMID · $DEFGUARD_IP"
  row "Storage / bridge" "$DATASTORE / $BRIDGE"
  printf '  %sdominios%s\n' "$D" "$N"
  row "Dominio" "$DOMAIN"; row "Enrollment" "$ENROLL_DOMAIN"; row "Panel" "$PANEL_DOMAIN"; row "Endpoint VPN" "$VPN_DOMAIN"
  printf '  %svpn%s\n' "$D" "$N"
  row "Rango" "$VPN_CIDR"; row "Puerto UDP" "$WG_PORT"
  printf '  %susuario%s\n' "$D" "$N"
  row "Usuario" "$ADMIN_USER"; row "Email" "$ADMIN_EMAIL"
  if [ "$SSH_PUB_KEY" = PENDIENTE ]; then row "Clave SSH" "PENDIENTE"; else row "Clave SSH" "$(printf '%s' "$SSH_PUB_KEY" | cut -c1-32)…"; fi
  echo
  cross_check
  [ "$ISSUES" = 1 ] && printf '  %s Corrige lo marcado con "Editar una sección"\n\n' "$WARN"
}

# --- Plantillas ----------------------------------------------------------------------
PH_VARS="PVE_IP PREFIX GATEWAY DNS LAN_CIDR NODE_NAME DOMAIN DISK DISK_ANSWER DISK_TXT EXTRA_DISKS MAC MAC_FILTER KEYBOARD COUNTRY TIMEZONE
NGINX_IP DEFGUARD_IP NGINX_VMID DEFGUARD_VMID DATASTORE BRIDGE ENROLL_DOMAIN PANEL_DOMAIN VPN_DOMAIN
VPN_CIDR WG_PORT ADMIN_USER ADMIN_EMAIL SSH_PUB_PATH SSH_PUB_KEY GEN_DATE"

OUT_ROOT=""
write_templates() {
  [ -d "$TPL_DIR" ] || die "No encuentro las plantillas en $TPL_DIR (clona el repo completo)."
  local f
  while IFS= read -r f; do
    _t "${f#"$TPL_DIR"/}" < "$f"
  done < <(find "$TPL_DIR" -type f | sort)
}

_t() {
  local path="$OUT_ROOT/$1" content v
  content=$(cat; printf x); content="${content%x}"
  for v in $PH_VARS; do content="${content//@@$v@@/${!v}}"; done
  mkdir -p "$(dirname "$path")"
  printf '%s' "$content" > "$path"
}

write_variables_md() {
  local f="$1" name desc files rec val
  {
    printf '# Variables de la instalación\n\n'
    printf 'Generado por `pve-bootstrap.sh` v%s el %s. **No contiene contraseñas.**\n' "$VERSION" "$GEN_DATE"
    printf 'Los valores están también en `pve-bootstrap.env`. `PENDIENTE` = falta rellenarlo (vuelve a Configurar).\n\n'
    printf '| Variable | Valor | Para qué | Dónde se usa | Qué hacer |\n|---|---|---|---|---|\n'
    while IFS='|' read -r name desc files rec; do
      [ -z "$name" ] && continue
      val="${!name}"
      [ "$name" = SSH_PUB_KEY ] && [ "$val" != PENDIENTE ] && val="$(printf '%s' "$val" | cut -c1-24)…"
      printf '| `%s` | `%s` | %s | %s | %s |\n' "$name" "$val" "$desc" "$files" "$rec"
    done <<'EOF'
PVE_IP|IP del host Proxmox|answer.toml, first-boot, terraform, ansible|Reservar fuera del DHCP
PREFIX|Máscara de red corta|answer.toml, first-boot|Guardar
GATEWAY|IP del router|answer.toml, first-boot|Guardar
DNS|Servidor DNS|answer.toml, first-boot|Guardar
LAN_CIDR|Red local (calculada)|nginx (panel solo LAN)|Guardar
NODE_NAME|Nombre del nodo|answer.toml, terraform|Guardar
DISK|Disco donde se instala (SE BORRA): nombre o max/min|answer.toml, elegir-disco.sh|Con max/min se elige al instalar; con nombre, compruébalo con lsblk
EXTRA_DISKS|Otros discos internos: all = borrar y añadir como datos1, datos2... · vacío = no tocar|first-boot|Comprueba que no tienen nada que quieras conservar
MAC|MAC de la tarjeta de red (auto = la que tenga cable)|answer.toml, elegir-disco.sh|Si quieres otra tarjeta, ponla (ip link)
KEYBOARD|Teclado de la consola|answer.toml|Guardar
COUNTRY|País|answer.toml|Guardar
TIMEZONE|Zona horaria|answer.toml|Guardar
NGINX_IP|IP del CT de nginx|first-boot, nginx, ansible|Reservar fuera del DHCP; reenviar 80/443 aquí
DEFGUARD_IP|IP de la VM de Defguard|first-boot, nginx, ansible|Reservar fuera del DHCP; reenviar el UDP aquí
NGINX_VMID|ID del CT de nginx|first-boot|Guardar
DEFGUARD_VMID|ID de la VM de Defguard|first-boot|Guardar
DATASTORE|Storage de discos|first-boot, terraform|Guardar
BRIDGE|Bridge de red|first-boot, terraform|Guardar
DOMAIN|Dominio principal|answer.toml|Guardar
ENROLL_DOMAIN|Enrollment de Defguard (público)|nginx|DNS → tu IP pública
PANEL_DOMAIN|Panel de Defguard (solo LAN/VPN)|nginx|DNS → IP de nginx, sin proxy
VPN_DOMAIN|Endpoint de WireGuard|asistente de Defguard|DNS → tu IP pública, sin proxy
VPN_CIDR|Rango de la VPN|nginx, asistente de Defguard|Guardar
WG_PORT|Puerto UDP de WireGuard|cloud-init de Defguard|Abrirlo en el router
ADMIN_USER|Usuario no-root|first-boot, cloud-init, ansible|Guardar
ADMIN_EMAIL|Email del admin|answer.toml|Guardar
SSH_PUB_PATH|Ruta de tu clave pública (si SSH_PUB_KEY está vacía)|lectura de la clave|Guardar
SSH_PUB_KEY|Clave pública SSH|answer.toml, first-boot, cloud-init, terraform|Guardar (la privada nunca)
EOF
    printf '\n## Secretos (no están aquí)\n\n| Secreto | Dónde aparece |\n|---|---|\n'
    printf '| Contraseña de root | La eliges al crear la ISO (`privado/datos/ROOT-PASSWORD.txt` si la genera el script) |\n'
    printf '| Contraseña de %s, root del CT, PostgreSQL | Las genera el servidor en el primer arranque → `INSTALACION-DATOS.md` |\n' "$ADMIN_USER"
    printf '| Token de Terraform | Lo crea el servidor → `privado/datos/proxmox_token` (opción 4) |\n'
    printf '| Certificados | `privado/certs/` |\n'
  } > "$f"
}

to_win() { if has cygpath; then cygpath -w "$1"; else printf '%s' "$1"; fi; }

# empaqueta la carpeta $1/infra en $2(.zip|.tar.gz) -> OUT_FILE
pack() {
  local src="$1" out="$2"; OUT_FILE=""
  case "$PACKER" in
    zip)        ( cd "$src" && zip -qr "$out.zip" infra ) && OUT_FILE="$out.zip" ;;
    powershell) powershell.exe -NoProfile -Command \
                  "Compress-Archive -Path '$(to_win "$src/infra")' -DestinationPath '$(to_win "$out.zip")'" \
                  >/dev/null && OUT_FILE="$out.zip" ;;
    python)     ( cd "$src" && "$PY" -m zipfile -c "$out.zip" infra ) && OUT_FILE="$out.zip" ;;
    tar)        tar czf "$out.tar.gz" -C "$src" infra && OUT_FILE="$out.tar.gz" ;;
  esac
  [ -n "$OUT_FILE" ] && [ -f "$OUT_FILE" ]
}

# --- 1. Configurar -----------------------------------------------------------------
# Escribe pve-bootstrap.env, la carpeta infra/ y el zip
generate_repo() {
  CUR_SECTION=""; header
  printf '  %sGuardando%s\n\n' "$B" "$N"
  # Con --config no reescribo tu archivo (conserva tus comentarios)
  if [ "${1:-}" != keep ]; then save_env "$CFG_FILE"; printf '  %s %s\n' "$OK" "$CFG_FILE"; fi
  OUT_ROOT="$HL_DIR"
  mkdir -p "$HL_DIR" "$PRIV/certs" "$PRIV/iso" "$PRIV/datos"
  write_templates
  save_env "$HL_DIR/pve-bootstrap.env"
  write_variables_md "$HL_DIR/VARIABLES.md"
  printf '  %s %s %s(server/, terraform/, ansible/, privado/)%s\n' "$OK" "$HL_DIR" "$D" "$N"

  local tmp; tmp=$(mktemp -d 2>/dev/null || mktemp -d -t pvebootstrap)
  TMPDIR_HL="$tmp"
  OUT_ROOT="$tmp/infra"; write_templates; cp "$HL_DIR/pve-bootstrap.env" "$HL_DIR/VARIABLES.md" "$OUT_ROOT/"
  local zipname; zipname="$(pwd)/infra-$(date +%Y%m%d)"
  rm -f "$zipname.zip" "$zipname.tar.gz"
  pack "$tmp" "$zipname" && printf '  %s %s %s(copia sin privado/)%s\n' "$OK" "$(basename "$OUT_FILE")" "$D" "$N"
  rm -rf "$tmp"; TMPDIR_HL=""

  local pend="" i
  for i in DISK DOMAIN ADMIN_EMAIL SSH_PUB_KEY; do [ "${!i}" = PENDIENTE ] && pend="$pend $i"; done
  [ -n "$pend" ] && printf '\n  %s PENDIENTE:%s  %s(hacen falta para crear la ISO)%s\n' "$WARN" "$pend" "$D" "$N"
  printf '\n  %sSiguiente:%s copia tus certificados a %sinfra/privado/certs/%s y elige %sCrear la ISO%s.\n' \
    "$B" "$N" "$B" "$N" "$B" "$N"
}

# Configuración desde archivo, sin preguntas
configure_from_file() {
  CUR_SECTION=""; header
  printf '  %sConfiguración desde %s%s\n\n' "$B" "$CFG_FILE" "$N"
  load_env || die "No existe $CFG_FILE (copia pve-bootstrap.env.example a pve-bootstrap.env y rellénalo)."
  if ! validate_all; then
    printf '\n  %s Corrige %s y vuelve a ejecutar.\n' "$KO" "$CFG_FILE"
    return 1
  fi
  printf '  %s Todos los valores son válidos\n' "$OK"
  generate_repo keep
}

# do_configure guided|auto: pregunta, guarda y crea la ISO de una vez
do_configure() {
  local m="${1:-guided}"
  # Automático con pve-bootstrap.env ya existente: al guardar se reemplazaría, así que confirmo antes
  if [ "$m" = auto ] && [ -f "$CFG_FILE" ]; then
    CUR_SECTION=""; header
    printf '  %s Ya existe %s\n' "$WARN" "$CFG_FILE"
    printf '    %sAutomático lo reemplaza por valores típicos (se pierden tus datos y comentarios).%s\n\n' "$D" "$N"
    menu "¿Lo reemplazo?" "No|cancelar, no toco nada" "Sí|reemplazarlo al guardar"
    [ "$MENU_RESULT" = 1 ] || return
  fi
  # En Guiado, si ya hay pve-bootstrap.env, sus valores son los predeterminados
  if [ "$m" = guided ] && [ -f "$CFG_FILE" ]; then load_env; else detect_tz; fi
  MODE="$m"
  local i
  for i in 1 2 3 4 5 6; do run_section "$i"; done

  while :; do
    derive; summary
    local opts=("Guardar|pve-bootstrap.env + carpeta infra" "Editar una sección|cambiar algún dato" "Cancelar|no guardar nada")
    [ "$ISSUES" = 1 ] && opts[0]="Guardar igualmente|hay avisos arriba"
    menu "¿Qué hago?" "${opts[@]}"
    case "$MENU_RESULT" in
      0) break ;;
      1) menu "¿Qué sección?" "red|IP, máscara, gateway, DNS" "servidor|nodo, disco, MAC, teclado" \
              "servicios|IPs e IDs de nginx y Defguard" "dominios|dominio y subdominios" \
              "vpn|rango y puerto" "usuario|usuario, email, clave SSH"
         local s=$((MENU_RESULT + 1)); MODE="guided"; run_section "$s" ;;
      *) MODE=""; return ;;
    esac
  done
  MODE=""
  generate_repo
  do_iso
}

# "Usar pve-bootstrap.env": valida el archivo, guarda y crea la ISO
do_from_file() {
  if [ ! -f "$CFG_FILE" ]; then
    CUR_SECTION=""; header
    printf '  %s No existe %s\n' "$KO" "$CFG_FILE"
    printf '    %scopia pve-bootstrap.env.example a pve-bootstrap.env y rellénalo%s\n' "$D" "$N"
    pause; return
  fi
  if configure_from_file; then do_iso; else pause; fi
}

# --- 2. Crear la ISO ---------------------------------------------------------------
ISO_BASES="${PVE_BOOTSTRAP_ISO_BASES:-https://enterprise.proxmox.com/iso https://download.proxmox.com/iso}"

sha256_of() {
  if has sha256sum; then sha256sum "$1" | cut -d' ' -f1
  elif has shasum; then shasum -a 256 "$1" | cut -d' ' -f1
  else openssl dgst -sha256 "$1" 2>/dev/null | sed 's/.*= //'; fi
}

ISO_BUILD_SCRIPT='set -e
export DEBIAN_FRONTEND=noninteractive
cd "$WORK"
if ! command -v proxmox-auto-install-assistant >/dev/null 2>&1; then
  echo "Instalando proxmox-auto-install-assistant en el contenedor..."
  apt-get update -qq
  apt-get install -y -qq wget ca-certificates xorriso openssl >/dev/null
  wget -qO /usr/share/keyrings/proxmox-archive-keyring.gpg https://enterprise.proxmox.com/debian/proxmox-archive-keyring-trixie.gpg
  echo "deb [signed-by=/usr/share/keyrings/proxmox-archive-keyring.gpg] http://download.proxmox.com/debian/pve trixie pve-no-subscription" > /etc/apt/sources.list.d/pve.list
  apt-get update -qq
  apt-get install -y -qq proxmox-auto-install-assistant >/dev/null
fi
H=$(openssl passwd -6 -stdin < build/rootpw.txt)
rm -f build/rootpw.txt
case "$H" in "\$6\$"*) ;; *) echo "No se pudo calcular el hash de root"; exit 1 ;; esac
sed -i "s|@@ROOT_HASH@@|$H|" build/answer.toml
proxmox-auto-install-assistant validate-answer build/answer.toml
proxmox-auto-install-assistant prepare-iso "$SRC_ISO" --fetch-from iso --answer-file build/answer.toml --on-first-boot build/first-boot.sh
if [ -n "${DISK_MODE:-}" ]; then
  echo "Metiendo elegir-disco.sh en el instalador ($DISK_MODE)..."
  command -v unsquashfs >/dev/null 2>&1 || apt-get install -y -qq squashfs-tools >/dev/null
  # El instalador trae archivos especiales (dispositivos de overlayfs y xattrs trusted.*) que
  # no se pueden crear en disco sin permisos extra. Con "unsquashfs -pf" (squashfs-tools 4.6+)
  # se describe como texto y mksquashfs lo reconstruye: no hace falta extraerlo ni privilegios.
  SQV=$(unsquashfs -version 2>&1 | awk "NR==1 {print \$3}")
  case "$SQV" in
    4.[6-9]*|4.[1-9][0-9]*|[5-9].*) ;;
    *) echo "ERROR: hace falta squashfs-tools 4.6 o superior (hay ${SQV:-?}). Pon el disco (sda, nvme0n1...) en DISK y la MAC de la tarjeta en MAC."; exit 1 ;;
  esac
  OUT=$(ls -t ./*-auto-from-iso.iso | head -1)
  T=$(mktemp -d)
  xorriso -osirrox on -indev "$OUT" -extract /pve-installer.squashfs "$T/inst.sqfs" >/dev/null 2>&1 \
    || { echo "ERROR: esta ISO no tiene /pve-installer.squashfs (¿versión nueva de Proxmox?). Pon el disco (sda, nvme0n1...) en DISK y la MAC de la tarjeta en MAC."; exit 1; }
  # Mismos parámetros que el original (compresión, nivel y tamaño de bloque)
  unsquashfs -s "$T/inst.sqfs" > "$T/info"
  COMP=$(awk "/^Compression/ {print \$2; exit}" "$T/info")
  SQOPTS="-comp ${COMP:-zstd}"
  BS=$(awk "/^Block size/ {print \$3; exit}" "$T/info"); [ -n "$BS" ] && SQOPTS="$SQOPTS -b $BS"
  LVL=$(awk "/compression-level/ {print \$2; exit}" "$T/info"); [ -n "$LVL" ] && SQOPTS="$SQOPTS -Xcompression-level $LVL"
  # Archivo pseudo = cabecera de texto + datos. Solo edito la cabecera; los datos no se tocan
  unsquashfs -pf "$T/fs.pf" "$T/inst.sqfs" >/dev/null
  rm -f "$T/inst.sqfs"
  OFF=$(grep -abo -m1 "^# START OF DATA - DO NOT MODIFY$" "$T/fs.pf" | cut -d: -f1)
  [ -n "$OFF" ] || { echo "ERROR: no entiendo la descripción del instalador. Pon el disco (sda, nvme0n1...) en DISK y la MAC de la tarjeta en MAC."; exit 1; }
  head -c "$OFF" "$T/fs.pf" > "$T/cabecera"
  grep -q "^usr/bin/proxmox-fetch-answer [A-Za-z] " "$T/cabecera" \
    || { echo "ERROR: no encuentro proxmox-fetch-answer en el instalador. Pon el disco (sda, nvme0n1...) en DISK y la MAC de la tarjeta en MAC."; exit 1; }
  # El original pasa a .real y en su sitio va elegir-disco.sh
  sed -i "s|^usr/bin/proxmox-fetch-answer \([A-Za-z]\) |usr/bin/proxmox-fetch-answer.real \1 |" "$T/cabecera"
  cp build/elegir-disco.sh "$T/elegir-disco.sh"
  echo "usr/bin/proxmox-fetch-answer f 755 0 0 cat $T/elegir-disco.sh" > "$T/extra.pf"
  { cat "$T/cabecera"; tail -c +"$((OFF + 1))" "$T/fs.pf"; } \
    | mksquashfs - "$T/new.sqfs" -pf - -pf "$T/extra.pf" $SQOPTS -noappend -quiet -no-progress
  rm -f "$T/fs.pf"
  # Igual que proxmox-auto-install-assistant: se modifica la ISO en su sitio (-dev), sin tocar
  # la zona de arranque (keep) y conservando el UUID, que GRUB usa para encontrar el volumen.
  # Reescribirla entera (-outdev + replay) rompe el MBR/GPT híbrido de la ISO de Proxmox.
  UUID=$(xorriso -indev "$OUT" -report_el_torito as_mkisofs 2>/dev/null | sed -n "s/^--modification-date=.\([0-9]*\).*/\1/p")
  [ -n "$UUID" ] || { echo "ERROR: no puedo leer el UUID de la ISO"; exit 1; }
  cp "$OUT" "$OUT.new"
  xorriso -boot_image any keep -volume_date uuid "$UUID" -dev "$OUT.new" \
      -update "$T/new.sqfs" /pve-installer.squashfs >/dev/null 2>&1 \
    || { rm -f "$OUT.new"; echo "ERROR: no pude reempaquetar la ISO"; exit 1; }
  mv -f "$OUT.new" "$OUT"
  rm -rf "$T"
  echo "elegir-disco.sh instalado"
fi'

b64() { base64 < "$1" | tr -d '\n\r'; }

do_iso() {
  CUR_SECTION=""; header
  printf '  %sCrear la ISO%s\n\n' "$B" "$N"
  if ! load_env || [ ! -f "$HL_DIR/server/first-boot.sh" ]; then
    printf '  %s Primero elige Configurar.\n' "$KO"; pause; return
  fi
  derive

  # 1. datos obligatorios
  local miss="" v
  for v in DISK DOMAIN ADMIN_EMAIL SSH_PUB_KEY; do [ "${!v}" = PENDIENTE ] || [ -z "${!v}" ] && miss="$miss $v"; done
  if [ -n "$miss" ]; then
    printf '  %s Faltan datos:%s\n    %sVuelve a Configurar y rellénalos.%s\n' "$KO" "$miss" "$D" "$N"; pause; return
  fi
  printf '  %s Configuración completa\n' "$OK"

  # 2. herramienta para preparar la ISO
  local builder=""
  if has proxmox-auto-install-assistant && has xorriso && has openssl; then builder="local"
  elif has docker; then
    if docker info >/dev/null 2>&1; then
      builder="docker"
    else
      # Docker instalado pero parado: en Mac lo abro y espero a que arranque
      [ "$OS_KIND" = mac ] && { open -ga Docker 2>/dev/null || open -ga OrbStack 2>/dev/null; }
      wait_until 180 3 "Esperando a que Docker arranque..." docker info && builder="docker"
    fi
  fi
  case "$builder" in
    local)  printf '  %s proxmox-auto-install-assistant instalado\n' "$OK" ;;
    docker) printf '  %s Docker (prepararé la ISO dentro de un contenedor Debian)\n' "$OK" ;;
    *)
      printf '  %s Necesito Docker para preparar la ISO\n' "$KO"
      printf '    %sLa herramienta de Proxmox solo funciona en Debian; con Docker la ejecuto en un contenedor.%s\n' "$D" "$N"
      case "$OS_KIND" in
        mac) printf '    %sInstala Docker Desktop u OrbStack y ábrelo antes de volver aquí.%s\n' "$D" "$N" ;;
        win) printf '    %sInstala Docker Desktop y ábrelo antes de volver aquí.%s\n' "$D" "$N" ;;
        *)   printf '    %sInstala Docker (docs.docker.com/engine/install) y arráncalo.%s\n' "$D" "$N" ;;
      esac
      has docker && printf '    %sDocker está instalado pero no responde: ¿está abierto?%s\n' "$D" "$N"
      pause; return ;;
  esac
  has curl || { printf '  %s Falta curl\n' "$KO"; pause; return; }

  # 3. certificados
  local certs=1
  while :; do
    if [ -f "$PRIV/certs/fullchain.pem" ] && [ -f "$PRIV/certs/privkey.pem" ]; then
      if grep -q "BEGIN CERTIFICATE" "$PRIV/certs/fullchain.pem" && grep -q "PRIVATE KEY" "$PRIV/certs/privkey.pem"; then
        printf '  %s Certificados en privado/certs\n' "$OK"; certs=1; break
      fi
      printf '  %s Los archivos de privado/certs no parecen certificados PEM\n' "$KO"
    else
      printf '  %s No hay certificados en %s\n' "$WARN" "$PRIV/certs/"
    fi
    menu "¿Qué hago?" "Ya los copié|volver a comprobar" \
      "Seguir sin certificados|nginx con uno autofirmado temporal" "Volver|al menú"
    case "$MENU_RESULT" in 0) continue ;; 1) certs=0; break ;; *) return ;; esac
  done

  # 4. contraseña de root
  echo
  menu "Contraseña de root de Proxmox" "Generarla|aleatoria; la guardo en privado/datos/ROOT-PASSWORD.txt" "Escribirla yo|no se guarda en ningún sitio"
  local rootpw="" rp2 gen=0
  if [ "$MENU_RESULT" = 0 ]; then
    rootpw=$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 20); gen=1
  else
    while :; do
      printf '%s?%s Contraseña de root (mín. 8): ' "$G" "$N"; IFS= read -rs rootpw; echo
      printf '%s?%s Repítela: ' "$G" "$N"; IFS= read -rs rp2; echo
      [ "$rootpw" = "$rp2" ] && [ ${#rootpw} -ge 8 ] && break
      printf '  %s No coinciden o tiene menos de 8 caracteres\n' "$KO"
    done
  fi

  # 5. ISO oficial
  echo
  printf '  %sBuscando la última ISO de Proxmox VE...%s\n' "$D" "$N"
  local base="" iso="" idx
  for base in $ISO_BASES; do
    idx=$(curl -fsSL --retry 3 --retry-delay 5 --max-time 30 "$base/" 2>/dev/null) || continue
    iso=$(printf '%s' "$idx" | grep -o 'proxmox-ve_[0-9][0-9.]*-[0-9][0-9]*\.iso' | sort -u | sort -V | tail -1)
    [ -n "$iso" ] && break
  done
  [ -n "$iso" ] || { printf '  %s No pude consultar las ISOs de Proxmox (¿sin internet?)\n' "$KO"; pause; return; }
  printf '  %s Última versión: %s\n' "$OK" "$iso"
  local isopath="$PRIV/iso/$iso" sums want got
  sums=$(curl -fsSL --retry 3 --retry-delay 5 --max-time 30 "$base/SHA256SUMS" 2>/dev/null)
  want=$(printf '%s\n' "$sums" | awk -v f="$iso" '$2==f || $2=="*"f {print $1}' | head -1)
  if [ -f "$isopath" ] && [ -n "$want" ] && [ "$(sha256_of "$isopath")" = "$want" ]; then
    printf '  %s Ya estaba descargada y verificada\n' "$OK"
  else
    printf '  %sDescargando %s (unos 1,5 GB)...%s\n' "$D" "$iso" "$N"
    # -C -: si se corta, continúa donde se quedó; --retry: reintenta solo
    curl -fL --retry 5 --retry-delay 10 -C - --progress-bar -o "$isopath.part" "$base/$iso" \
      || { printf '  %s Falló la descarga (vuelve a intentarlo: seguirá donde se quedó)\n' "$KO"; pause; return; }
    mv "$isopath.part" "$isopath"
    if [ -n "$want" ]; then
      got=$(sha256_of "$isopath")
      [ "$got" = "$want" ] || { printf '  %s El SHA256 no coincide; borro la descarga\n' "$KO"; rm -f "$isopath"; pause; return; }
      printf '  %s Descargada y verificada (SHA256)\n' "$OK"
    else
      printf '  %s Descargada, pero no encontré el SHA256 para verificarla\n' "$WARN"
    fi
  fi

  # 6. preparar archivos
  local build="$PRIV/iso/build"
  rm -rf "$build"; mkdir -p "$build"; chmod 700 "$build"
  cp "$HL_DIR/server/answer.toml" "$build/answer.toml"
  # elegir-disco.sh va dentro del instalador si hay disco max/min o MAC automática
  local disk_mode=""
  case "$DISK" in max|min) disk_mode="disco $DISK" ;; esac
  case "$MAC" in auto|"") disk_mode="${disk_mode:+$disk_mode, }red automática" ;; esac
  [ -n "$disk_mode" ] && cp "$HL_DIR/server/elegir-disco.sh" "$build/elegir-disco.sh"
  ( umask 077; printf '%s' "$rootpw" > "$build/rootpw.txt" )
  {
    printf "EMBED_NGINX='%s'\n" "$(b64 "$HL_DIR/server/nginx-defguard.conf")"
    printf "EMBED_USERDATA='%s'\n" "$(b64 "$HL_DIR/server/defguard-user-data.yaml")"
    if [ "$certs" = 1 ]; then
      printf "EMBED_FULLCHAIN='%s'\n" "$(b64 "$PRIV/certs/fullchain.pem")"
      printf "EMBED_PRIVKEY='%s'\n" "$(b64 "$PRIV/certs/privkey.pem")"
    fi
  } > "$build/embed.txt"
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$line" = "# @@EMBED@@" ]; then cat "$build/embed.txt"; else printf '%s\n' "$line"; fi
  done < "$HL_DIR/server/first-boot.sh" > "$build/first-boot.sh"
  rm -f "$build/embed.txt"
  local size; size=$(wc -c < "$build/first-boot.sh" | tr -d ' ')
  [ "$size" -lt 1048576 ] || { printf '  %s first-boot.sh supera 1 MiB\n' "$KO"; rm -rf "$build"; pause; return; }
  printf '  %s first-boot.sh preparado (%s KB)\n' "$OK" "$((size / 1024))"

  # 7. crear la ISO
  printf '  %sCreando la ISO (puede tardar unos minutos)...%s\n' "$D" "$N"
  local rc=0
  if [ "$builder" = local ]; then
    if [ -n "$disk_mode" ] && [ "$(id -u)" != 0 ]; then
      printf '  %s Con DISK=max/min o MAC automática hay que crear la ISO como root (o con Docker)\n' "$KO"; rm -rf "$build"; pause; return
    fi
    ( export WORK="$PRIV/iso" SRC_ISO="$iso" DISK_MODE="$disk_mode"; bash -c "$ISO_BUILD_SCRIPT" ) || rc=$?
  else
    local mnt="$PRIV/iso"
    [ "$OS_KIND" = win ] && mnt=$(to_win "$PRIV/iso")
    MSYS_NO_PATHCONV=1 docker run --rm --platform linux/amd64 \
      -e WORK=/work -e SRC_ISO="$iso" -e DISK_MODE="$disk_mode" -v "$mnt:/work" debian:trixie \
      bash -c "$ISO_BUILD_SCRIPT" || rc=$?
  fi
  rm -f "$build/rootpw.txt"

  local out; out=$(ls -t "$PRIV"/iso/*auto*.iso 2>/dev/null | head -1)
  if [ "$rc" != 0 ] || [ -z "$out" ]; then
    printf '  %s No se pudo crear la ISO (código %s). Revisa los mensajes de arriba.\n' "$KO" "$rc"
    rm -rf "$build"; pause; return
  fi
  local final="$PRIV/iso/proxmox-auto-$(date +%Y%m%d).iso"
  rm -f "$final"; mv "$out" "$final"
  rm -rf "$build"   # contenía el hash de root y la clave del certificado

  if [ "$gen" = 1 ]; then
    ( umask 077; printf 'Contraseña de root de Proxmox (%s): %s\nPásala a tu gestor de contraseñas y borra este archivo.\n' "$(date '+%Y-%m-%d')" "$rootpw" > "$PRIV/datos/ROOT-PASSWORD.txt" )
  fi
  rootpw=""; rp2=""

  printf '\n%s%s%s\n' "$G" "$LINE" "$N"
  printf '%s%sISO lista.%s\n\n' "$G" "$B" "$N"
  printf '  %s%s%s\n' "$B" "$final" "$N"
  [ "$gen" = 1 ] && printf '  %s Contraseña de root en privado/datos/ROOT-PASSWORD.txt\n' "$WARN"
  [ "$certs" = 1 ] && printf '  %s La ISO lleva tu clave privada: guarda el USB como una contraseña\n' "$WARN"
  printf '\n  %sSiguientes pasos%s\n' "$B" "$N"
  printf '  1. Grábala en un USB con balenaEtcher\n'
  printf '  2. Arranca el servidor desde el USB → %sAutomated Installation%s\n' "$B" "$N"
  printf '     %s¡Borra el disco: %s!%s\n' "$Y" "$DISK_TXT" "$N"
  printf '  3. Espera 20-30 min y elige %sTraer datos del servidor%s\n' "$B" "$N"
  pause
}

# --- 3. Preparar mi PC --------------------------------------------------------------
tf_arch() { case "$(uname -m)" in x86_64|amd64) echo amd64 ;; arm64|aarch64) echo arm64 ;; *) echo amd64 ;; esac; }

install_terraform_zip() {
  local os ver dir url tmp
  case "$OS_KIND" in mac) os=darwin ;; win) os=windows ;; *) os=linux ;; esac
  ver=$(curl -fsSL --max-time 15 https://checkpoint-api.hashicorp.com/v1/check/terraform 2>/dev/null \
        | grep -o '"current_version":"[^"]*"' | cut -d'"' -f4)
  [ -n "$ver" ] || { printf '  %s No pude consultar la versión de Terraform\n' "$KO"; return 1; }
  dir="$HOME/.local/bin"; [ "$OS_KIND" = win ] && dir="$HOME/bin"
  mkdir -p "$dir"
  url="https://releases.hashicorp.com/terraform/${ver}/terraform_${ver}_${os}_$(tf_arch).zip"
  tmp=$(mktemp -d 2>/dev/null || mktemp -d -t tf)
  printf '  %sDescargando Terraform %s...%s\n' "$D" "$ver" "$N"
  curl -fsSL -o "$tmp/tf.zip" "$url" || { printf '  %s Falló la descarga\n' "$KO"; rm -rf "$tmp"; return 1; }
  if has unzip; then unzip -oq "$tmp/tf.zip" -d "$tmp"
  elif [ -n "$PY" ]; then "$PY" -m zipfile -e "$tmp/tf.zip" "$tmp"
  elif has powershell.exe; then powershell.exe -NoProfile -Command "Expand-Archive -Force '$(to_win "$tmp/tf.zip")' '$(to_win "$tmp")'" >/dev/null
  else printf '  %s No tengo cómo descomprimir (instala unzip)\n' "$KO"; rm -rf "$tmp"; return 1; fi
  if [ "$os" = windows ]; then mv "$tmp/terraform.exe" "$dir/"; else mv "$tmp/terraform" "$dir/" && chmod +x "$dir/terraform"; fi
  rm -rf "$tmp"
  printf '  %s Terraform %s en %s\n' "$OK" "$ver" "$dir"
  case ":$PATH:" in *":$dir:"*) ;; *) printf '    %sAñade a tu PATH: export PATH="%s:$PATH"%s\n' "$D" "$dir" "$N" ;; esac
}

install_terraform() {
  if [ "$OS_KIND" = mac ] && has brew; then
    brew tap hashicorp/tap && brew install hashicorp/tap/terraform && printf '  %s Terraform\n' "$OK"
  else
    install_terraform_zip
  fi
}

install_ansible() {
  case "$OS_KIND" in
    mac)
      if has brew; then brew install ansible && printf '  %s Ansible\n' "$OK"
      else printf '  %s Instala Homebrew (brew.sh) y vuelve; Ansible se instala con brew\n' "$WARN"; fi ;;
    win)
      printf '  %s Ansible no funciona en Windows directamente. Usa WSL (wsl --install) y ejecuta este script ahí\n' "$WARN" ;;
    *)
      local cmd=""
      if has apt-get; then cmd="sudo apt-get install -y ansible"
      elif has dnf; then cmd="sudo dnf install -y ansible"
      elif has pacman; then cmd="sudo pacman -S --noconfirm ansible"
      fi
      if [ -z "$cmd" ]; then printf '  %s No conozco tu gestor de paquetes; instala ansible a mano\n' "$WARN"; return; fi
      printf '  Voy a ejecutar: %s%s%s\n' "$B" "$cmd" "$N"
      menu "¿Lo ejecuto? (te pedirá tu contraseña de sudo)" "Sí|instalar Ansible" "No|lo hago yo"
      [ "$MENU_RESULT" = 0 ] && { $cmd && printf '  %s Ansible\n' "$OK"; } ;;
  esac
}

add_ssh_config() {
  local cfg="$HOME/.ssh/config" mark="# >>> pve-bootstrap >>>"
  if [ -f "$cfg" ] && grep -q "$mark" "$cfg"; then printf '  %s Accesos ya en ~/.ssh/config\n' "$OK"; return; fi
  mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
  local key="${SSH_PUB_PATH%.pub}" idl=""
  # Con 1Password u otro agente no hay clave privada en disco: no pongo IdentityFile
  [ -f "$(expand_path "$key")" ] && idl="  IdentityFile $key"
  cat >> "$cfg" <<EOF

$mark
Host pve
  HostName $PVE_IP
  User root
$idl
Host nginx
  HostName $NGINX_IP
  User root
$idl
Host defguard
  HostName $DEFGUARD_IP
  User $ADMIN_USER
$idl
# <<< pve-bootstrap <<<
EOF
  chmod 600 "$cfg"
  printf '  %s Añadido a ~/.ssh/config: ssh pve · ssh nginx · ssh defguard\n' "$OK"
}

do_prep_pc() {
  CUR_SECTION=""; header
  printf '  %sPreparar mi PC%s\n\n' "$B" "$N"
  local have_cfg=0; load_env && have_cfg=1
  local t=0 a=0 k=0 d=0 s=0
  has terraform && t=1; has ansible && a=1
  if has docker && docker info >/dev/null 2>&1; then d=1; fi
  { [ -n "$SSH_PUB_KEY" ] && [ "$SSH_PUB_KEY" != PENDIENTE ]; } || load_ssh_key
  [ "$SSH_PUB_KEY" != PENDIENTE ] && k=1
  grep -q "# >>> pve-bootstrap >>>" "$HOME/.ssh/config" 2>/dev/null && s=1
  mark "Terraform" "$t" "no instalado"
  mark "Ansible" "$a" "no instalado"
  mark "Clave SSH" "$k" "no encontrada"
  mark "Docker (para crear la ISO)" "$d" "no instalado o no arrancado"
  mark "Accesos en ~/.ssh/config" "$s" "ssh pve / nginx / defguard"
  echo
  if [ $((t + a + k + s)) = 4 ]; then
    printf '  %s Todo listo.\n' "$OK"
    [ "$d" = 1 ] || printf '  %s Docker lo instalas tú: Docker Desktop u OrbStack (Mac), Docker Desktop (Windows)\n' "$WARN"
    pause; return
  fi
  menu "¿Qué hago?" "Instalar lo que falta|preguntando antes de lo que necesite sudo" "Volver|al menú"
  [ "$MENU_RESULT" = 0 ] || return
  echo
  [ "$t" = 1 ] || install_terraform
  [ "$a" = 1 ] || install_ansible
  if [ "$k" = 0 ]; then
    [ -z "$SSH_PUB_PATH" ] && SSH_PUB_PATH="~/.ssh/id_ed25519.pub"
    local m="$MODE"; MODE="guided"; check_ssh_key; MODE="$m"
  fi
  if [ "$s" = 0 ]; then
    if [ "$have_cfg" = 1 ]; then add_ssh_config
    else printf '  %s Los accesos SSH se añaden después de Configurar\n' "$WARN"; fi
  fi
  [ "$d" = 1 ] || printf '  %s Docker lo instalas tú: Docker Desktop u OrbStack (Mac), Docker Desktop (Windows)\n' "$WARN"
  pause
}

# --- 4. Traer datos del servidor -----------------------------------------------------
do_fetch() {
  CUR_SECTION=""; header
  printf '  %sTraer datos del servidor%s\n\n' "$B" "$N"
  load_env || { printf '  %s Primero elige Configurar.\n' "$KO"; pause; return; }
  has scp || { printf '  %s Falta scp (OpenSSH)\n' "$KO"; pause; return; }
  mkdir -p "$PRIV/datos"; chmod 700 "$PRIV/datos" 2>/dev/null
  local dest="$PRIV/datos/INSTALACION-DATOS.md" err
  printf '  %sConectando con root@%s...%s\n' "$D" "$PVE_IP" "$N"
  # Espera en vez de fallar: red que aún no responde (o permiso de red local en
  # macOS) y servidor que todavía está terminando el primer arranque
  local waited=0 limit=2700 every msg hint=""
  # macOS pide permiso de «Red local» la primera vez que la Terminal conecta con tu red
  [ "$OS_KIND" = mac ] && hint=" Si macOS pregunta por la «Red local», pulsa Permitir."
  while :; do
    err=$(scp -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes \
          "root@$PVE_IP:/root/INSTALACION-DATOS.md" "$dest" 2>&1) && break
    if printf '%s' "$err" | grep -q "IDENTIFICATION HAS CHANGED"; then
      printf '\r\033[2K  %s La huella SSH de %s cambió (normal tras reinstalar)\n' "$WARN" "$PVE_IP"
      menu "¿Borro la huella vieja y reintento?" "Sí|ssh-keygen -R $PVE_IP" "No|volver"
      [ "$MENU_RESULT" = 0 ] || return
      ssh-keygen -R "$PVE_IP" >/dev/null 2>&1; continue
    fi
    if printf '%s' "$err" | grep -qi "no such file"; then
      every=30; msg="El servidor aún está con el primer arranque; espero a que termine..."
    elif printf '%s' "$err" | grep -Eqi "no route to host|network is unreachable|host is down|timed out|connection refused|connection reset|connection closed"; then
      every=5; msg="Esperando a que el servidor responda...$hint"
    else
      printf '\r\033[2K  %s No pude conectar:\n%s\n' "$KO" "$(printf '%s' "$err" | sed 's/^/    /')"
      printf '%s' "$err" | grep -qi "permission denied" && \
        printf '    %s¿Está tu clave SSH cargada? (ssh-add -l)%s\n' "$D" "$N"
      pause; return
    fi
    if [ "$waited" -ge "$limit" ]; then
      printf '\r\033[2K  %s Sigo sin poder traer los datos tras %s min.\n' "$KO" "$((limit / 60))"
      printf '    %sMira el progreso: ssh root@%s tail -f /var/log/pve-bootstrap.log%s\n' "$D" "$PVE_IP" "$N"
      pause; return
    fi
    printf '\r\033[2K  %s %s %s(%s min · Ctrl+C para cancelar)%s' "$WARN" "$msg" "$D" "$((waited / 60))" "$N"
    sleep "$every"; waited=$((waited + every))
  done
  printf '\r\033[2K'
  chmod 600 "$dest"
  printf '  %s Copiado a tu ordenador: %sinfra/privado/datos/INSTALACION-DATOS.md%s\n' "$OK" "$B" "$N"
  local tok
  tok=$(sed -n 's/.*\(terraform@pve!tf=[A-Za-z0-9-]*\).*/\1/p' "$dest" | head -1)
  if [ -n "$tok" ]; then
    ( umask 077; printf '%s' "$tok" > "$PRIV/datos/proxmox_token" )
    printf '  %s Token de Terraform en %sinfra/privado/datos/proxmox_token%s\n' "$OK" "$B" "$N"
  else
    printf '  %s El archivo no trae token (mira la tabla de estado)\n' "$WARN"
  fi
  grep -q "Estado: Todo correcto" "$dest" && printf '  %s El primer arranque terminó sin fallos\n' "$OK" \
    || printf '  %s El primer arranque tuvo fallos: abre el archivo y mira la tabla\n' "$WARN"
  echo
  printf '  Ya tienes los datos en tu ordenador. En el servidor sigue quedando una copia\n'
  printf '  en %s/root/INSTALACION-DATOS.md%s, con todas las contraseñas en texto plano.\n\n' "$B" "$N"
  menu "¿Borro la copia del servidor?" "Sí, bórrala (Recommended)|ya tengo la mía en infra/privado/datos" "No|la dejo en el servidor"
  if [ "$MENU_RESULT" = 0 ]; then
    ssh -o ConnectTimeout=10 "root@$PVE_IP" 'shred -u /root/INSTALACION-DATOS.md 2>/dev/null || rm -f /root/INSTALACION-DATOS.md' \
      && printf '  %s Borrada del servidor. Tu copia sigue en infra/privado/datos/\n' "$OK"
  fi
  printf '\n  Ábrelo con: %scat %s%s\n' "$B" "$dest" "$N"
  printf '  %sPasa las contraseñas a tu gestor; el paso a paso de lo que falta está dentro.%s\n' "$D" "$N"
  pause
}

# --- Programa principal ---------------------------------------------------------------
main() {
  detect_os
  check_tools
  # --solo-config: comportamiento antiguo, solo genera infra/ (sin ISO)
  if [ "$SOLO_CONFIG" = 1 ]; then configure_from_file; exit $?; fi
  # --config: valida el archivo, genera infra/ y crea la ISO
  if [ -n "$CONFIG_ARG" ]; then
    configure_from_file || exit 1
    do_iso; exit $?
  fi
  alt_on
  if [ "$MODE" = auto ]; then do_configure auto; fi
  while :; do
    CUR_SECTION=""; header
    show_tools
    menu "¿Qué quieres hacer?" \
      "Iniciar|configurar y crear la ISO" \
      "Conectar mi PC|preparar tu PC y traer datos del servidor" \
      "Mantenimiento|rehacer la ISO" \
      "Salir|"
    case "$MENU_RESULT" in
      0) menu_iniciar ;;
      1) menu_conectar ;;
      2) menu_mantenimiento ;;
      *) alt_off; exit 0 ;;
    esac
  done
}

# Submenús del menú principal. "Volver" (o cualquier otra salida) regresa al principal
menu_iniciar() {
  CUR_SECTION=""; header
  menu "¿Cómo lo configuro?" \
    "Guiado|te pregunto cada dato, guardo y creo la ISO" \
    "Automático|valores típicos, guardo y creo la ISO" \
    "Usar pve-bootstrap.env|valido el archivo, guardo y creo la ISO" \
    "Volver|al menú principal"
  case "$MENU_RESULT" in
    0) do_configure guided ;;
    1) do_configure auto ;;
    2) do_from_file ;;
  esac
}

menu_conectar() {
  CUR_SECTION=""; header
  menu "¿Qué hago?" \
    "Preparar mi PC|Terraform, Ansible, SSH" \
    "Traer datos del servidor|contraseñas y token tras instalar" \
    "Volver|al menú principal"
  case "$MENU_RESULT" in
    0) do_prep_pc ;;
    1) do_fetch ;;
  esac
}

menu_mantenimiento() {
  CUR_SECTION=""; header
  menu "¿Qué hago?" \
    "Rehacer la ISO|con la configuración que ya existe, sin volver a configurar" \
    "Volver|al menú principal"
  case "$MENU_RESULT" in
    0) do_iso ;;
  esac
}

main "$@"
