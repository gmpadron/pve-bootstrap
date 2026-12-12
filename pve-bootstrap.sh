#!/usr/bin/env bash
# =============================================================================
#  pve-bootstrap.sh — Proxmox + Defguard instalados desde una sola ISO
#
#  Servidores   uno o varios: pve-bootstrap.env es el 00, pve-bootstrap-01.env el 01...
#               cada uno es independiente (con su Defguard y nginx) o un nodo
#               que se une al cluster de otro. Crea la ISO de cada uno.
#  Mi PC        Terraform, Ansible y SSH · traer los datos de cada servidor
#               tras instalar · unir los nodos a su cluster
#
#  Funciona en Linux, macOS (bash 3.2) y Windows (Git Bash o WSL).
#  No usa sudo sin preguntarte y solo escribe en ./infra (y en ~/.ssh si le
#  pides crear la clave o añadir los accesos).
#
#  Uso:  bash pve-bootstrap.sh [--config pve-bootstrap.env] [--auto] [--simple] [--no-color]
#
#  Licencia MIT. https://github.com/<tu-usuario>/pve-bootstrap
# =============================================================================

VERSION="3.0"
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

  --config F  valida el archivo F (y que no choque con los demás .env),
              genera su carpeta en infra y crea su ISO
              (copia pve-bootstrap.env.example a pve-bootstrap.env y rellénalo)
  --solo-config  valida TODOS los .env (o solo F con --config) y regenera
              infra, sin crear ninguna ISO
  --auto      añadir servidor con valores típicos; solo pregunta lo imprescindible
  --simple    menús con números en vez de flechas (útil en Windows)
  --no-color  sin colores (también con NO_COLOR=1)

Varios servidores: pve-bootstrap.env es el 00, pve-bootstrap-01.env el 01...
Todo se guarda en ./infra. Lo privado (certificados, ISOs, contraseñas,
datos de los servidores) va en ./infra/privado, que está en .gitignore.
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
# Carpeta donde están los .env: pve-bootstrap.env (servidor 00), pve-bootstrap-01.env (01)...
CFG_DIR="$(dirname "$CFG_FILE")"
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
SECTIONS="servidores · mi pc"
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
  local s out="${SRV_ID:+$SRV_ID · }" sep="" list="$SECTIONS"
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
# Un nodo no tiene nginx, Defguard ni VPN propios: solo red, servidor, dominio y usuario
SEC_LIST="1 2 3 4 5 6"; SEC_POS=1
set_sections() {
  if [ "$TIPO" = nodo ]; then SEC_LIST="1 2 4 6"; CONFIG_SECTIONS="red servidor dominios usuario"
  else SEC_LIST="1 2 3 4 5 6"; CONFIG_SECTIONS="red servidor servicios dominios vpn usuario"; fi
}
secn() { echo "$SEC_POS/$(echo $SEC_LIST | wc -w | tr -d ' ')"; }
sec_red() {
  CUR_SECTION="red"; header
  printf '  %sRed local del servidor%s  %s%s%s\n\n' "$B" "$N" "$D" "$(secn)" "$N"
  ask PVE_IP  "IP del host Proxmox"          "$PVE_IP"  v_ip
  ask PREFIX  "Máscara (24 = 255.255.255.0)" "$PREFIX"  v_prefix
  [ -z "$GATEWAY" ] && GATEWAY="$(first3 "$PVE_IP").1"
  ask GATEWAY "Gateway (IP del router)"      "$GATEWAY" v_ip
  ask DNS     "Servidor DNS"                 "$DNS"     v_ip
}

sec_servidor() {
  CUR_SECTION="servidor"; header
  printf '  %sServidor%s  %s%s%s\n\n' "$B" "$N" "$D" "$(secn)" "$N"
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
  printf '  %sCT de nginx y VM de Defguard%s  %s%s%s\n\n' "$B" "$N" "$D" "$(secn)" "$N"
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
  printf '  %sDominios%s  %s%s%s\n\n' "$B" "$N" "$D" "$(secn)" "$N"
  ask DOMAIN     "Tu dominio"                           "$DOMAIN"     v_domain 1 1
  # Un nodo solo usa el dominio para su nombre completo (pve02.midominio.com)
  [ "$TIPO" = nodo ] && return
  ask ENROLL_SUB "Subdominio del enrollment (público)"  "$ENROLL_SUB" v_label
  ask PANEL_SUB  "Subdominio del panel (solo LAN/VPN)"  "$PANEL_SUB"  v_label
  ask VPN_SUB    "Subdominio del endpoint VPN"          "$VPN_SUB"    v_label
}

sec_vpn() {
  CUR_SECTION="vpn"; header
  printf '  %sVPN (WireGuard)%s  %s%s%s\n\n' "$B" "$N" "$D" "$(secn)" "$N"
  ask VPN_CIDR "Rango de la VPN"      "$VPN_CIDR" v_cidr
  VPN_CIDR="$(net_of "${VPN_CIDR%/*}" "${VPN_CIDR#*/}")/${VPN_CIDR#*/}"
  ask WG_PORT  "Puerto UDP WireGuard" "$WG_PORT"  v_port
}

sec_usuario() {
  CUR_SECTION="usuario"; header
  printf '  %sUsuario, SSH y certificados%s  %s%s%s\n\n' "$B" "$N" "$D" "$(secn)" "$N"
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
    # 2. Agente SSH (1Password, Bitwarden, llavero...)
    if agent_key; then
      printf '  %s Clave del agente SSH: %s%s…%s\n' "$OK" "$D" "$(printf '%s' "$SSH_PUB_KEY" | cut -c1-40)" "$N"; return
    fi
    printf '  %s No existe %s\n' "$WARN" "$SSH_PUB_PATH"
    local opts=("Pegar la clave pública|ssh-ed25519 AAAA... (de tu gestor de contraseñas, por ejemplo)")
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

show_status() {
  printf '  %sServidores%s\n' "$B" "$N"
  local info num tipo cl node ip pfx ngx dg id adm sp t st all
  info=$(all_info)
  if [ -z "$info" ]; then
    printf '  %s Aún no hay ninguno: empieza por %sServidores → Añadir servidor%s\n' "$WARN" "$B" "$N"
  else
    while IFS='|' read -r num tipo cl node ip pfx ngx dg id adm; do
      [ -n "$num" ] || continue
      sp="$PRIV/$id"; all=1
      t="indep."; [ "$tipo" = nodo ] && t="nodo de $cl"
      if ls "$sp"/proxmox-auto-*.iso >/dev/null 2>&1; then st="ISO $OK"; else st="ISO ${D}–${N}"; all=0; fi
      if [ -f "$sp/datos/INSTALACION-DATOS.md" ]; then st="$st · datos $OK"; else st="$st · datos ${D}–${N}"; all=0; fi
      if [ "$tipo" = nodo ]; then
        if [ -f "$sp/datos/EN-CLUSTER" ]; then st="$st · cluster $OK"; else st="$st · cluster ${D}–${N}"; all=0; fi
      fi
      if [ "$all" = 1 ]; then printf '  %s ' "$OK"; else printf '  %s ' "$WARN"; fi
      printf '%s %s %s  %s\n' "$(pad "$id" 10)" "$(pad "$ip" 15)" "$(pad "$t" 10)" "$st"
    done <<EOF
$info
EOF
  fi
  local c=0; [ -f "$PRIV/certs/fullchain.pem" ] && [ -f "$PRIV/certs/privkey.pem" ] && c=1
  mark "Certificados en privado/certs" "$c" "opcional: sin ellos, autofirmado temporal"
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
set_defaults() {
  TIPO="independiente"; CLUSTER=""
  PVE_IP="192.168.1.200"; PREFIX="24"; GATEWAY=""; DNS="1.1.1.1"
  NODE_NAME="pve01"; DISK=""; MAC=""; EXTRA_DISKS=""; KEYBOARD="en-us"; COUNTRY="us"; TIMEZONE="UTC"
  NGINX_IP=""; DEFGUARD_IP=""; NGINX_VMID="100"; DEFGUARD_VMID="110"; DATASTORE="local-lvm"; BRIDGE="vmbr0"
  DOMAIN=""; ENROLL_SUB="enroll"; PANEL_SUB="defguard"; VPN_SUB="vpn"
  VPN_CIDR="10.10.0.0/24"; WG_PORT="51820"
  ADMIN_USER="admin"; ADMIN_EMAIL=""; SSH_PUB_PATH=""; SSH_PUB_KEY="PENDIENTE"
}
set_defaults

ENV_VARS="TIPO CLUSTER PVE_IP PREFIX GATEWAY DNS NODE_NAME DISK EXTRA_DISKS MAC KEYBOARD COUNTRY TIMEZONE NGINX_IP DEFGUARD_IP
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

# --- Varios servidores ---------------------------------------------------------------
# pve-bootstrap.env es el servidor 00, pve-bootstrap-01.env el 01, y así hasta el 99.
# Cada uno tiene su carpeta NN-nombre en infra/servidores, infra/terraform e infra/privado.
env_num() {
  local b="${1##*/}"
  case "$b" in
    pve-bootstrap.env) echo 00 ;;
    pve-bootstrap-[0-9][0-9].env) b="${b#pve-bootstrap-}"; echo "${b%.env}" ;;
  esac
}
env_file() { if [ "$1" = 00 ]; then echo "$CFG_DIR/pve-bootstrap.env"; else echo "$CFG_DIR/pve-bootstrap-$1.env"; fi; }
env_files() {
  local f
  [ -f "$CFG_DIR/pve-bootstrap.env" ] && echo "$CFG_DIR/pve-bootstrap.env"
  for f in "$CFG_DIR"/pve-bootstrap-[0-9][0-9].env; do [ -f "$f" ] && echo "$f"; done
}
next_num() {
  local i=0 n
  while [ "$i" -le 99 ]; do
    n=$(printf '%02d' "$i"); [ -f "$(env_file "$n")" ] || { echo "$n"; return 0; }
    i=$((i + 1))
  done
  return 1
}

# Rutas del servidor actual (CFG_FILE). load_env lo llama; vuelve a llamarlo si cambias NODE_NAME
set_server() {
  local f="${1:-$CFG_FILE}"
  SRV_NUM=$(env_num "$f"); [ -n "$SRV_NUM" ] || SRV_NUM="00"
  SRV_ID="$SRV_NUM-$NODE_NAME"
  SRV_DIR="$HL_DIR/servidores/$SRV_ID"
  SRV_PRIV="$PRIV/$SRV_ID"
  TF_DIR="$HL_DIR/terraform/$SRV_ID"
}

# Si cambiaste el nombre del nodo, sus carpetas (NN-nombre) se renombran en vez de duplicarse
fix_srv_dirs() {
  local base d
  for base in "$HL_DIR/servidores" "$HL_DIR/terraform" "$PRIV"; do
    for d in "$base/$SRV_NUM"-*; do
      [ -d "$d" ] && [ "$d" != "$base/$SRV_ID" ] && [ ! -e "$base/$SRV_ID" ] && mv "$d" "$base/$SRV_ID"
    done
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
#  pve-bootstrap.env es el 00, pve-bootstrap-01.env el 01, y así.
#  Generado el $GEN_DATE. Sin secretos (las contraseñas se generan en el servidor).
#  ⚠️  Tiene datos de tu red: no lo subas a un repo público.
# =============================================================================

# --- Tipo --------------------------------------------------------------------
TIPO='$TIPO'              # independiente = con su Defguard y nginx · nodo = solo Proxmox, se une a un cluster
CLUSTER='$CLUSTER'        # solo nodos: número del servidor al que se une (00 = pve-bootstrap.env)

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
  } > "$f"
}

v_tipo() { VMSG="Escribe independiente o nodo"; case "$1" in independiente|nodo) return 0 ;; esac; return 1; }
v_num2() { local re='^[0-9][0-9]$'; VMSG="Número de 2 cifras del servidor al que se une (00 = pve-bootstrap.env)"; [[ $1 =~ $re ]]; }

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
      printf '  %s EXTRA_DISKS=all: se BORRARÁN los demás discos internos y se añadirán como almacenamiento\n' "$WARN" ;;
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
  [ "$TIPO" != nodo ] && VPN_CIDR="$(net_of "${VPN_CIDR%/*}" "${VPN_CIDR#*/}")/${VPN_CIDR#*/}"
  set_server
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
  # Textos del README de cada servidor
  if [ "$TIPO" = nodo ]; then
    PRINCIPAL_ID=$(env_id "$CLUSTER"); [ -n "$PRINCIPAL_ID" ] || PRINCIPAL_ID="$CLUSTER"
    TIPO_TXT="nodo del cluster de $PRINCIPAL_ID"
    SERVICIOS_MD="| Qué | Dónde | IP |
|---|---|---|
| Proxmox VE (nodo) | host \`$NODE_NAME\` | $PVE_IP |
| Cluster | se une al de \`$PRINCIPAL_ID\` | — |"
    FIRSTBOOT_TXT="actualiza Proxmox, crea tu usuario, descarga las plantillas y prepara los
   discos. No crea Defguard ni nginx: los del cluster están en \`$PRINCIPAL_ID\`."
    PASO5="5. \`pve-bootstrap.sh\` → **Mi PC → Unir nodos al cluster**: lo une al cluster de
   \`$PRINCIPAL_ID\`. Después se gestiona con el Terraform de \`terraform/$PRINCIPAL_ID/\`
   poniendo \`node_name = \"$NODE_NAME\"\`."
    IPS_TXT="$PVE_IP"
  else
    PRINCIPAL_ID="$SRV_ID"; TIPO_TXT="independiente"
    SERVICIOS_MD="| Qué | Dónde | IP |
|---|---|---|
| Proxmox VE | host \`$NODE_NAME\` | $PVE_IP |
| nginx (proxy reverso, 80/443) | CT $NGINX_VMID | $NGINX_IP |
| Defguard (Core, DB, Edge, Gateway) | VM $DEFGUARD_VMID | $DEFGUARD_IP |
| VPN WireGuard | UDP $WG_PORT | $VPN_CIDR |"
    FIRSTBOOT_TXT="actualiza Proxmox, crea tu usuario, el token de Terraform, la VM de Defguard
   y el CT de nginx, y lo deja todo funcionando."
    PASO5="5. A mano: router, DNS y el asistente de Defguard (te lo explica \`INSTALACION-DATOS.md\`).
   Para crear VMs: \`terraform/$SRV_ID/\`."
    IPS_TXT="$PVE_IP, $NGINX_IP ni $DEFGUARD_IP"
  fi
}

row() { local v="$2" c="$N"; [ "$v" = PENDIENTE ] && c="$Y"; printf '  %s %s%s%s\n' "$(pad "$1" 24)" "$c" "$v" "$N"; }

summary() {
  CUR_SECTION=""; header
  printf '  %sResumen de %s%s  %s(%s)%s\n\n' "$B" "$SRV_ID" "$N" "$D" "$TIPO_TXT" "$N"
  printf '  %sred%s\n' "$D" "$N"
  row "IP del host" "$PVE_IP/$PREFIX"; row "Gateway" "$GATEWAY"; row "DNS" "$DNS"
  printf '  %sservidor%s\n' "$D" "$N"
  row "Nodo" "$NODE_NAME"; row "Disco (se borra)" "${DISK_TXT:-$DISK}"; row "MAC" "$MAC"
  row "Otros discos" "$( [ "$EXTRA_DISKS" = all ] && echo 'todos: borrar y añadir (datos1, datos2...)' || echo 'no tocar')"
  row "Teclado / país" "$KEYBOARD / $COUNTRY"; row "Zona horaria" "$TIMEZONE"
  if [ "$TIPO" != nodo ]; then
    printf '  %sservicios%s\n' "$D" "$N"
    row "nginx" "CT $NGINX_VMID · $NGINX_IP"; row "Defguard" "VM $DEFGUARD_VMID · $DEFGUARD_IP"
    row "Storage / bridge" "$DATASTORE / $BRIDGE"
    printf '  %sdominios%s\n' "$D" "$N"
    row "Dominio" "$DOMAIN"; row "Enrollment" "$ENROLL_DOMAIN"; row "Panel" "$PANEL_DOMAIN"; row "Endpoint VPN" "$VPN_DOMAIN"
    printf '  %svpn%s\n' "$D" "$N"
    row "Rango" "$VPN_CIDR"; row "Puerto UDP" "$WG_PORT"
  else
    printf '  %sdominio%s\n' "$D" "$N"
    row "Dominio" "$DOMAIN"
  fi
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
VPN_CIDR WG_PORT ADMIN_USER ADMIN_EMAIL SSH_PUB_PATH SSH_PUB_KEY GEN_DATE
TIPO CLUSTER SRV_ID PRINCIPAL_ID TIPO_TXT SERVICIOS_MD FIRSTBOOT_TXT PASO5 IPS_TXT CLUSTER_NODES"

# render PLANTILLA DESTINO: copia cambiando cada @@VAR@@ por su valor
render() {
  local src="$1" dst="$2" content v
  content=$(cat "$src"; printf x); content="${content%x}"
  for v in $PH_VARS; do content="${content//@@$v@@/${!v}}"; done
  mkdir -p "$(dirname "$dst")"
  printf '%s' "$content" > "$dst"
}
render_dir() {
  local src="$1" dst="$2" f
  [ -d "$src" ] || die "No encuentro las plantillas en $src (clona el repo completo)."
  while IFS= read -r f; do render "$f" "$dst/${f#"$src"/}"; done < <(find "$src" -type f | sort)
}

write_variables_md() {
  local f="$1" name desc files rec val
  {
    printf '# Variables de %s\n\n' "$SRV_ID"
    printf 'Generado por `pve-bootstrap.sh` v%s el %s. **No contiene contraseñas.**\n' "$VERSION" "$GEN_DATE"
    printf 'Los valores están también en `%s`. `PENDIENTE` = falta rellenarlo.\n\n' "$(basename "$(env_file "$SRV_NUM")")"
    printf '| Variable | Valor | Para qué | Dónde se usa | Qué hacer |\n|---|---|---|---|---|\n'
    while IFS='|' read -r name desc files rec; do
      [ -z "$name" ] && continue
      # Un nodo no tiene nginx, Defguard ni VPN
      if [ "$TIPO" = nodo ]; then
        case "$name" in NGINX_*|DEFGUARD_*|DATASTORE|BRIDGE|ENROLL_DOMAIN|PANEL_DOMAIN|VPN_*|WG_PORT) continue ;; esac
      else
        [ "$name" = CLUSTER ] && continue
      fi
      val="${!name}"
      [ "$name" = SSH_PUB_KEY ] && [ "$val" != PENDIENTE ] && val="$(printf '%s' "$val" | cut -c1-24)…"
      printf '| `%s` | `%s` | %s | %s | %s |\n' "$name" "$val" "$desc" "$files" "$rec"
    done <<'EOF'
TIPO|independiente (con Defguard y nginx) o nodo (solo Proxmox, se une a un cluster)|first-boot|Guardar
CLUSTER|Número del servidor al que se une este nodo|Unir nodos al cluster|Guardar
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
    printf '| Contraseña de root | La eliges al crear la ISO (`privado/%s/datos/ROOT-PASSWORD.txt` si la genera el script) |\n' "$SRV_ID"
    if [ "$TIPO" = nodo ]; then
      printf '| Contraseña de %s | La genera el servidor en el primer arranque → `INSTALACION-DATOS.md` |\n' "$ADMIN_USER"
      printf '| Token de Terraform | El del servidor principal (`privado/%s/datos/proxmox_token`) |\n' "$PRINCIPAL_ID"
    else
      printf '| Contraseña de %s, root del CT, PostgreSQL | Las genera el servidor en el primer arranque → `INSTALACION-DATOS.md` |\n' "$ADMIN_USER"
      printf '| Token de Terraform | Lo crea el servidor → `privado/%s/datos/proxmox_token` (Mi PC → Traer datos) |\n' "$SRV_ID"
      printf '| Certificados | `privado/certs/` (o `privado/%s/certs/` si este servidor usa otros) |\n' "$SRV_ID"
    fi
  } > "$f"
}

# Terraform del servidor cargado (independiente). Sus nodos se gestionan desde aquí.
write_tf() {
  CLUSTER_NODES=$(cluster_members "$SRV_NUM" | awk '{printf "%s\"%s\"", (NR > 1 ? ", " : ""), $0}')
  CLUSTER_NODES="[$CLUSTER_NODES]"
  render_dir "$TPL_DIR/terraform" "$TF_DIR"
}

# Inventario de Ansible con todos los servidores
write_inventory() {
  all_info | awk -F'|' -v q="'" '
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
      print "# Generado por pve-bootstrap.sh con todos los servidores; se rehace al guardar uno."
      print "# Grupos: proxmox (los hosts), nginx y defguard (los de cada servidor independiente)."
      print "all:"
      print "  children:"
      grp("proxmox", "proxmox"); grp("nginx", "nginx"); grp("defguard", "defguard")
    }' > "$HL_DIR/ansible/inventory.yml"
}

write_infra_readme() {
  local num tipo cl node ip pfx ngx dg id adm t
  {
    printf '# Infraestructura\n\n'
    printf 'Generado por `pve-bootstrap.sh` el %s. Se rehace cada vez que guardas un servidor.\n\n' "$GEN_DATE"
    printf '| Servidor | Tipo | IP | Detalles |\n|---|---|---|---|\n'
    all_info | while IFS='|' read -r num tipo cl node ip pfx ngx dg id adm; do
      t="independiente"; [ "$tipo" = nodo ] && t="nodo del cluster de $(env_id "$cl")"
      printf '| `%s` | %s | %s | [README](servidores/%s/README.md) |\n' "$id" "$t" "$ip" "$id"
    done
    cat <<'EOF'

## Carpetas

| Carpeta | Qué hay | ¿A git? |
|---|---|---|
| `servidores/NN-nombre/` | Lo que va dentro de la ISO de cada servidor, su README y `VARIABLES.md` | Sí |
| `terraform/NN-nombre/` | Un Terraform por servidor independiente. Los nodos de un cluster se gestionan desde el de su principal | Sí (sin el estado) |
| `ansible/` | Inventario con todos los servidores y playbooks | Sí |
| `privado/` | Certificados, ISOs, contraseñas y datos de cada servidor | **No** |

## Cómo se usa

- **Servidores → Añadir servidor**: el primero se guarda en `pve-bootstrap.env` (00) y los
  siguientes en `pve-bootstrap-01.env`, `-02.env`… Cada uno es *independiente* (con su
  Defguard y su nginx) o *nodo* (solo Proxmox; se une al cluster de otro).
- **Servidores → Crear ISOs**: valida todos los `.env` y crea la ISO de los que elijas.
- **Mi PC → Traer datos**: tras instalar, copia los datos de cada servidor a `privado/NN-nombre/datos/`.
- **Mi PC → Unir nodos al cluster**: une cada nodo al cluster de su servidor principal.

> Al guardar un servidor se regeneran sus archivos de `servidores/` y `terraform/`
> (`versions.tf`, `variables.tf` y el README; tus `.tf` no se tocan). `privado/` no se toca nunca.
EOF
  } > "$HL_DIR/README.md"
}

# Lo común a todos: ansible, privado, .gitignore, inventario y README
write_shared() {
  render_dir "$TPL_DIR/ansible" "$HL_DIR/ansible"
  render_dir "$TPL_DIR/privado" "$PRIV"
  render "$TPL_DIR/.gitignore" "$HL_DIR/.gitignore"
  write_inventory
  write_infra_readme
}

# Escribe la carpeta del servidor cargado, su Terraform y lo común de infra/
generate_server() {
  derive
  fix_srv_dirs
  mkdir -p "$SRV_DIR" "$SRV_PRIV/datos" "$PRIV/certs" "$PRIV/iso"
  chmod 700 "$PRIV" "$SRV_PRIV" "$SRV_PRIV/datos" 2>/dev/null
  local f n
  for f in "$TPL_DIR"/server/*; do
    n="${f##*/}"
    if [ "$TIPO" = nodo ]; then
      case "$n" in nginx-defguard.conf|defguard-user-data.yaml) rm -f "$SRV_DIR/$n"; continue ;; esac
    fi
    render "$f" "$SRV_DIR/$n"
  done
  save_env "$SRV_DIR/pve-bootstrap.env"
  write_variables_md "$SRV_DIR/VARIABLES.md"
  # Terraform: uno por servidor independiente; un nodo se añade al de su principal
  if [ "$TIPO" = nodo ]; then
    local pf; pf=$(env_file "$CLUSTER")
    [ -f "$pf" ] && ( load_env "$pf"; derive; write_tf )
  else
    write_tf
  fi
  write_shared
  printf '  %s infra/servidores/%s %s(y terraform/%s)%s\n' "$OK" "$SRV_ID" "$D" "$PRINCIPAL_ID" "$N"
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

# Copia de infra/ sin privado/ ni el estado de Terraform (puede tener secretos)
pack_infra() {
  has tar || return 0
  local tmp zipname; tmp=$(mktemp -d 2>/dev/null || mktemp -d -t pvebootstrap)
  TMPDIR_HL="$tmp"; mkdir -p "$tmp/infra"
  tar -C "$HL_DIR" --exclude=privado --exclude=.terraform --exclude='*.tfstate' \
      --exclude='*.tfstate.*' --exclude='*.tfvars' -cf - . | tar -C "$tmp/infra" -xf -
  zipname="$(pwd)/infra-$(date +%Y%m%d)"
  rm -f "$zipname.zip" "$zipname.tar.gz"
  pack "$tmp" "$zipname" && printf '  %s %s %s(copia sin privado/ ni estado de Terraform)%s\n' "$OK" "$(basename "$OUT_FILE")" "$D" "$N"
  rm -rf "$tmp"; TMPDIR_HL=""
}

# --- Servidores: añadir, editar, generar -------------------------------------------------
# Pregunta las secciones del servidor cargado y enseña el resumen. Devuelve 1 si cancelas.
configure_loop() {
  MODE="$1"; set_sections
  local i pos=0 nums
  for i in $SEC_LIST; do pos=$((pos + 1)); SEC_POS=$pos; run_section "$i"; set_server; done
  while :; do
    derive; summary
    local opts=("Guardar|$(basename "$CFG_FILE") + infra, y creo la ISO" "Editar una sección|cambiar algún dato" "Cancelar|no guardar nada")
    [ "$ISSUES" = 1 ] && opts[0]="Guardar igualmente|hay avisos arriba"
    menu "¿Qué hago?" "${opts[@]}"
    case "$MENU_RESULT" in
      0) break ;;
      1) local sopts=() snums=()
         for i in $SEC_LIST; do
           snums+=("$i")
           case "$i" in
             1) sopts+=("red|IP, máscara, gateway, DNS") ;;
             2) sopts+=("servidor|nodo, disco, MAC, teclado") ;;
             3) sopts+=("servicios|IPs e IDs de nginx y Defguard") ;;
             4) sopts+=("dominios|dominio y subdominios") ;;
             5) sopts+=("vpn|rango y puerto") ;;
             6) sopts+=("usuario|usuario, email, clave SSH") ;;
           esac
         done
         menu "¿Qué sección?" "${sopts[@]}"
         SEC_POS=$((MENU_RESULT + 1)); MODE="guided"; run_section "${snums[$MENU_RESULT]}"; set_server ;;
      *) MODE=""; return 1 ;;
    esac
  done
  MODE=""
}

# Guarda el .env del servidor cargado, genera infra/ y comprueba que no choque con los demás
save_server() {
  CUR_SECTION=""; header
  printf '  %sGuardando %s%s\n\n' "$B" "$SRV_ID" "$N"
  derive
  save_env "$CFG_FILE"; printf '  %s %s\n' "$OK" "$CFG_FILE"
  generate_server
  pack_infra
  echo
  if ! check_envs; then
    printf '\n  %s Corrige los .env (o usa %sServidores → Editar un servidor%s) y crea la ISO después.\n' "$KO" "$B" "$N"
    return 1
  fi
}

# Añadir servidor: tipo, modo, preguntas, siguiente .env libre y su ISO
do_add() {
  local num info m="${1:-}" n t node id
  num=$(next_num) || { CUR_SECTION=""; header; printf '  %s Ya hay 100 servidores (00-99)\n' "$KO"; pause; return; }
  info=$(all_info)
  local tipo="independiente" cl=""
  if [ -n "$info" ]; then
    CUR_SECTION=""; header
    local opts=("Independiente|con su propio Defguard y nginx") cls=("")
    while IFS='|' read -r n t _ node _ _ _ _ id _; do
      [ "$t" = nodo ] && continue
      opts+=("Nodo de $id|solo Proxmox; se une al cluster de $node"); cls+=("$n")
    done <<EOF
$info
EOF
    opts+=("Volver|al menú")
    menu "¿Qué servidor añado? (será el $num)" "${opts[@]}"
    [ "$MENU_RESULT" -ge $(( ${#opts[@]} - 1 )) ] && return
    [ "$MENU_RESULT" -gt 0 ] && { tipo="nodo"; cl="${cls[$MENU_RESULT]}"; }
  fi
  if [ -z "$m" ]; then
    CUR_SECTION=""; header
    menu "¿Cómo lo configuro?" "Guiado|te pregunto cada dato" \
      "Automático|valores típicos; solo pregunto lo imprescindible" "Volver|al menú"
    case "$MENU_RESULT" in 0) m=guided ;; 1) m=auto ;; *) return ;; esac
  fi
  # Valores de partida: los del principal (nodo) o del primer servidor, con nombre e IPs nuevos
  if [ -n "$info" ]; then
    if [ "$tipo" = nodo ]; then load_env "$(env_file "$cl")"; else load_env "$(env_files | head -1)"; fi
    NODE_NAME=$(printf 'pve%02d' $((10#$num + 1)))
    PVE_IP=$(free_ip "$PVE_IP")
    if [ "$tipo" = independiente ]; then
      NGINX_IP=$(free_ip "$PVE_IP" "$PVE_IP")
      DEFGUARD_IP=$(free_ip "$NGINX_IP" "$PVE_IP $NGINX_IP")
    fi
    MAC="auto"
  else
    set_defaults; detect_tz
  fi
  TIPO="$tipo"; CLUSTER="$cl"
  CFG_FILE=$(env_file "$num"); set_server
  configure_loop "$m" || return
  if save_server; then make_isos "$CFG_FILE"; else pause; fi
}

# Editar un servidor: vuelve a preguntar con sus valores, guarda y rehace su ISO
do_edit() {
  local files=() opts=() f
  while IFS= read -r f; do [ -n "$f" ] && files+=("$f"); done < <(env_files)
  CUR_SECTION=""; header
  [ ${#files[@]} -gt 0 ] || { printf '  %s Aún no hay servidores\n' "$WARN"; pause; return; }
  for f in "${files[@]}"; do
    load_env "$f" nokey
    opts+=("$SRV_ID|$(basename "$f") · $PVE_IP · $TIPO")
  done
  opts+=("Volver|al menú")
  menu "¿Qué servidor edito?" "${opts[@]}"
  [ "$MENU_RESULT" -lt ${#files[@]} ] || return
  CFG_FILE="${files[$MENU_RESULT]}"
  load_env "$CFG_FILE"
  configure_loop guided || return
  if save_server; then make_isos "$CFG_FILE"; else pause; fi
}

# Valida los .env dados (y todos entre sí) y, si todo está bien, genera infra/.
# Devuelve 1 si hay errores (entonces no escribe nada).
generate_from_files() {
  local f bad=0
  for f in "$@"; do
    load_env "$f"
    printf '  %s%s%s  %s(%s)%s\n' "$B" "$SRV_ID" "$N" "$D" "$(basename "$f")" "$N"
    validate_all || bad=1
    echo
  done
  [ "$bad" = 0 ] || { printf '  %s Corrige los errores de arriba y vuelve a intentarlo.\n' "$KO"; return 1; }
  check_envs || { printf '\n  %s Corrige los .env y vuelve a intentarlo.\n' "$KO"; return 1; }
  for f in "$@"; do load_env "$f"; validate_all >/dev/null; generate_server; done
  pack_infra
}

# Crear ISOs: valida todos los .env, regenera infra/ y crea las ISOs que elijas
do_isos() {
  local files=() f
  CUR_SECTION=""; header
  printf '  %sCrear ISOs desde los .env%s\n\n' "$B" "$N"
  while IFS= read -r f; do [ -n "$f" ] && files+=("$f"); done < <(env_files)
  if [ ${#files[@]} = 0 ]; then
    printf '  %s No hay ningún .env en %s\n' "$KO" "$CFG_DIR"
    printf '    %sAñade un servidor, o copia pve-bootstrap.env.example a pve-bootstrap.env y rellénalo%s\n' "$D" "$N"
    pause; return
  fi
  generate_from_files "${files[@]}" || { pause; return; }
  printf '\n  %s Todos los .env son válidos\n\n' "$OK"
  local opts=() pend=() iso
  for f in "${files[@]}"; do
    load_env "$f" nokey
    iso=$(ls -t "$SRV_PRIV"/proxmox-auto-*.iso 2>/dev/null | head -1)
    if [ -n "$iso" ]; then opts+=("$SRV_ID|ya tiene ISO: la rehago")
    else opts+=("$SRV_ID|sin ISO"); pend+=("$f"); fi
  done
  local first=()
  if [ ${#pend[@]} -gt 0 ]; then first=("Las que faltan|${#pend[@]} servidor(es) sin ISO"); fi
  [ ${#files[@]} -gt 1 ] && first+=("Todas|${#files[@]} ISOs, una por servidor")
  menu "¿Qué ISO creo?" "${first[@]}" "${opts[@]}" "Ninguna|volver al menú"
  local k="$MENU_RESULT" nf=${#first[@]}
  if [ "$k" -lt "$nf" ]; then
    case "${first[$k]%%|*}" in
      "Las que faltan") make_isos "${pend[@]}" ;;
      *) make_isos "${files[@]}" ;;
    esac
  elif [ "$k" -lt $((nf + ${#files[@]})) ]; then
    make_isos "${files[$((k - nf))]}"
  fi
}

# --- Crear la ISO -------------------------------------------------------------------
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

# Herramienta para crear la ISO → ISO_BUILDER (local o docker). Devuelve 1 si no hay.
iso_builder() {
  ISO_BUILDER=""
  if has proxmox-auto-install-assistant && has xorriso && has openssl; then ISO_BUILDER="local"
  elif has docker; then
    if docker info >/dev/null 2>&1; then
      ISO_BUILDER="docker"
    else
      # Docker instalado pero parado: en Mac lo abro y espero a que arranque
      [ "$OS_KIND" = mac ] && { open -ga Docker 2>/dev/null || open -ga OrbStack 2>/dev/null; }
      wait_until 180 3 "Esperando a que Docker arranque..." docker info && ISO_BUILDER="docker"
    fi
  fi
  case "$ISO_BUILDER" in
    local)  printf '  %s proxmox-auto-install-assistant instalado\n' "$OK" ;;
    docker) printf '  %s Docker (prepararé las ISOs dentro de un contenedor Debian)\n' "$OK" ;;
    *)
      printf '  %s Necesito Docker para preparar la ISO\n' "$KO"
      printf '    %sLa herramienta de Proxmox solo funciona en Debian; con Docker la ejecuto en un contenedor.%s\n' "$D" "$N"
      case "$OS_KIND" in
        mac) printf '    %sInstala Docker Desktop u OrbStack y ábrelo antes de volver aquí.%s\n' "$D" "$N" ;;
        win) printf '    %sInstala Docker Desktop y ábrelo antes de volver aquí.%s\n' "$D" "$N" ;;
        *)   printf '    %sInstala Docker (docs.docker.com/engine/install) y arráncalo.%s\n' "$D" "$N" ;;
      esac
      has docker && printf '    %sDocker está instalado pero no responde: ¿está abierto?%s\n' "$D" "$N"
      return 1 ;;
  esac
  has curl || { printf '  %s Falta curl\n' "$KO"; return 1; }
}

# Última ISO oficial de Proxmox, descargada y verificada en privado/iso → ISO_SRC
iso_download() {
  printf '  %sBuscando la última ISO de Proxmox VE...%s\n' "$D" "$N"
  local base="" iso="" idx
  for base in $ISO_BASES; do
    idx=$(curl -fsSL --retry 3 --retry-delay 5 --max-time 30 "$base/" 2>/dev/null) || continue
    iso=$(printf '%s' "$idx" | grep -o 'proxmox-ve_[0-9][0-9.]*-[0-9][0-9]*\.iso' | sort -u | sort -V | tail -1)
    [ -n "$iso" ] && break
  done
  [ -n "$iso" ] || { printf '  %s No pude consultar las ISOs de Proxmox (¿sin internet?)\n' "$KO"; return 1; }
  printf '  %s Última versión: %s\n' "$OK" "$iso"
  local isopath="$PRIV/iso/$iso" sums want got
  mkdir -p "$PRIV/iso"
  sums=$(curl -fsSL --retry 3 --retry-delay 5 --max-time 30 "$base/SHA256SUMS" 2>/dev/null)
  want=$(printf '%s\n' "$sums" | awk -v f="$iso" '$2==f || $2=="*"f {print $1}' | head -1)
  if [ -f "$isopath" ] && [ -n "$want" ] && [ "$(sha256_of "$isopath")" = "$want" ]; then
    printf '  %s Ya estaba descargada y verificada\n' "$OK"
  else
    printf '  %sDescargando %s (unos 1,5 GB)...%s\n' "$D" "$iso" "$N"
    # -C -: si se corta, continúa donde se quedó; --retry: reintenta solo
    curl -fL --retry 5 --retry-delay 10 -C - --progress-bar -o "$isopath.part" "$base/$iso" \
      || { printf '  %s Falló la descarga (vuelve a intentarlo: seguirá donde se quedó)\n' "$KO"; return 1; }
    mv "$isopath.part" "$isopath"
    if [ -n "$want" ]; then
      got=$(sha256_of "$isopath")
      [ "$got" = "$want" ] || { printf '  %s El SHA256 no coincide; borro la descarga\n' "$KO"; rm -f "$isopath"; return 1; }
      printf '  %s Descargada y verificada (SHA256)\n' "$OK"
    else
      printf '  %s Descargada, pero no encontré el SHA256 para verificarla\n' "$WARN"
    fi
  fi
  ISO_SRC="$iso"
}

# Certificados del servidor cargado: privado/NN-nombre/certs si existe, si no privado/certs.
# → CERT_DIR y CERTS (1 = los meto en la ISO). Devuelve 1 si eliges Volver.
iso_certs() {
  CERTS=0
  [ "$TIPO" = nodo ] && return 0     # un nodo no tiene nginx
  while :; do
    CERT_DIR="$PRIV/certs"
    [ -f "$SRV_PRIV/certs/fullchain.pem" ] && CERT_DIR="$SRV_PRIV/certs"
    if [ -f "$CERT_DIR/fullchain.pem" ] && [ -f "$CERT_DIR/privkey.pem" ]; then
      if grep -q "BEGIN CERTIFICATE" "$CERT_DIR/fullchain.pem" && grep -q "PRIVATE KEY" "$CERT_DIR/privkey.pem"; then
        printf '  %s Certificados en %s\n' "$OK" "${CERT_DIR#"$HL_DIR"/}"; CERTS=1; return 0
      fi
      printf '  %s Los archivos de %s no parecen certificados PEM\n' "$KO" "${CERT_DIR#"$HL_DIR"/}"
    else
      printf '  %s No hay certificados en privado/certs/ (ni en privado/%s/certs/)\n' "$WARN" "$SRV_ID"
    fi
    menu "¿Qué hago?" "Ya los copié|volver a comprobar" \
      "Seguir sin certificados|nginx con uno autofirmado temporal" "Volver|al menú"
    case "$MENU_RESULT" in 0) continue ;; 1) return 0 ;; *) return 1 ;; esac
  done
}

# Crea la ISO del servidor cargado con la ISO oficial ISO_SRC y la contraseña ROOTPW.
# → ISO_OUT. Devuelve 1 si falla.
iso_build() {
  local build="$PRIV/iso/build"
  rm -rf "$build"; mkdir -p "$build"; chmod 700 "$build"
  cp "$SRV_DIR/answer.toml" "$build/answer.toml"
  # elegir-disco.sh va dentro del instalador si hay disco max/min o MAC automática
  local disk_mode=""
  case "$DISK" in max|min) disk_mode="disco $DISK" ;; esac
  case "$MAC" in auto|"") disk_mode="${disk_mode:+$disk_mode, }red automática" ;; esac
  [ -n "$disk_mode" ] && cp "$SRV_DIR/elegir-disco.sh" "$build/elegir-disco.sh"
  ( umask 077; printf '%s' "$ROOTPW" > "$build/rootpw.txt" )
  {
    if [ "$TIPO" != nodo ]; then
      printf "EMBED_NGINX='%s'\n" "$(b64 "$SRV_DIR/nginx-defguard.conf")"
      printf "EMBED_USERDATA='%s'\n" "$(b64 "$SRV_DIR/defguard-user-data.yaml")"
    fi
    if [ "$CERTS" = 1 ]; then
      printf "EMBED_FULLCHAIN='%s'\n" "$(b64 "$CERT_DIR/fullchain.pem")"
      printf "EMBED_PRIVKEY='%s'\n" "$(b64 "$CERT_DIR/privkey.pem")"
    fi
  } > "$build/embed.txt"
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$line" = "# @@EMBED@@" ]; then cat "$build/embed.txt"; else printf '%s\n' "$line"; fi
  done < "$SRV_DIR/first-boot.sh" > "$build/first-boot.sh"
  rm -f "$build/embed.txt"
  local size; size=$(wc -c < "$build/first-boot.sh" | tr -d ' ')
  [ "$size" -lt 1048576 ] || { printf '  %s first-boot.sh supera 1 MiB\n' "$KO"; rm -rf "$build"; return 1; }
  printf '  %s first-boot.sh preparado (%s KB)\n' "$OK" "$((size / 1024))"

  printf '  %sCreando la ISO de %s (puede tardar unos minutos)...%s\n' "$D" "$SRV_ID" "$N"
  local rc=0
  if [ "$ISO_BUILDER" = local ]; then
    if [ -n "$disk_mode" ] && [ "$(id -u)" != 0 ]; then
      printf '  %s Con DISK=max/min o MAC automática hay que crear la ISO como root (o con Docker)\n' "$KO"; rm -rf "$build"; return 1
    fi
    ( export WORK="$PRIV/iso" SRC_ISO="$ISO_SRC" DISK_MODE="$disk_mode"; bash -c "$ISO_BUILD_SCRIPT" ) || rc=$?
  else
    local mnt="$PRIV/iso"
    [ "$OS_KIND" = win ] && mnt=$(to_win "$PRIV/iso")
    MSYS_NO_PATHCONV=1 docker run --rm --platform linux/amd64 \
      -e WORK=/work -e SRC_ISO="$ISO_SRC" -e DISK_MODE="$disk_mode" -v "$mnt:/work" debian:trixie \
      bash -c "$ISO_BUILD_SCRIPT" || rc=$?
  fi
  rm -f "$build/rootpw.txt"

  local out; out=$(ls -t "$PRIV"/iso/*-auto-from-iso.iso 2>/dev/null | head -1)
  if [ "$rc" != 0 ] || [ -z "$out" ]; then
    printf '  %s No se pudo crear la ISO de %s (código %s). Revisa los mensajes de arriba.\n' "$KO" "$SRV_ID" "$rc"
    rm -rf "$build"; rm -f "$PRIV"/iso/*-auto-from-iso.iso; return 1
  fi
  # Una ISO por servidor: la nueva sustituye a las anteriores de ese servidor
  mkdir -p "$SRV_PRIV"
  rm -f "$SRV_PRIV"/proxmox-auto-*.iso
  ISO_OUT="$SRV_PRIV/proxmox-auto-$SRV_ID-$(date +%Y%m%d).iso"
  mv "$out" "$ISO_OUT"
  rm -rf "$build"   # contenía el hash de root y la clave del certificado
}

# Crea la ISO de cada .env dado (ya validados y generados)
make_isos() {
  local files=("$@") f n=$# done_list="" fail=0 gen=0 rp2 pwmode
  CUR_SECTION=""; header
  if [ "$n" = 1 ]; then printf '  %sCrear la ISO%s\n\n' "$B" "$N"; else printf '  %sCrear %s ISOs%s\n\n' "$B" "$n" "$N"; fi
  # Datos obligatorios
  local miss bad=0 v
  for f in "${files[@]}"; do
    load_env "$f"; miss=""
    for v in DISK DOMAIN ADMIN_EMAIL SSH_PUB_KEY; do { [ "${!v}" = PENDIENTE ] || [ -z "${!v}" ]; } && miss="$miss $v"; done
    [ -n "$miss" ] && { printf '  %s %s: faltan datos:%s\n' "$KO" "$SRV_ID" "$miss"; bad=1; }
  done
  [ "$bad" = 0 ] || { printf '    %sRellénalos (Servidores → Editar un servidor) y vuelve a intentarlo.%s\n' "$D" "$N"; pause; return; }
  printf '  %s Configuración completa\n' "$OK"
  iso_builder || { pause; return; }

  # Contraseña de root
  echo
  if [ "$n" = 1 ]; then
    menu "Contraseña de root de Proxmox" "Generarla|aleatoria; la guardo en privado/NN-nombre/datos/ROOT-PASSWORD.txt" \
      "Escribirla yo|no se guarda en ningún sitio"
  else
    menu "Contraseña de root de Proxmox" "Generar una para cada uno|aleatorias; en privado/NN-nombre/datos/ROOT-PASSWORD.txt" \
      "Escribirla yo|la misma para todos; no se guarda"
  fi
  pwmode="$MENU_RESULT"; ROOTPW=""
  if [ "$pwmode" = 1 ]; then
    while :; do
      printf '%s?%s Contraseña de root (mín. 8): ' "$G" "$N"; IFS= read -rs ROOTPW; echo
      printf '%s?%s Repítela: ' "$G" "$N"; IFS= read -rs rp2; echo
      [ "$ROOTPW" = "$rp2" ] && [ ${#ROOTPW} -ge 8 ] && break
      printf '  %s No coinciden o tiene menos de 8 caracteres\n' "$KO"
    done
    rp2=""
  fi

  # ISO oficial (una vez para todas)
  echo
  iso_download || { ROOTPW=""; pause; return; }

  for f in "${files[@]}"; do
    load_env "$f"; derive
    printf '\n  %s%s%s  %s(%s)%s\n' "$B" "$SRV_ID" "$N" "$D" "$TIPO_TXT" "$N"
    iso_certs || { ROOTPW=""; return; }
    [ "$pwmode" = 0 ] && ROOTPW=$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 20)
    if iso_build; then
      if [ "$pwmode" = 0 ]; then
        ( umask 077; mkdir -p "$SRV_PRIV/datos"
          printf 'Contraseña de root de Proxmox de %s (%s): %s\nPásala a tu gestor de contraseñas y borra este archivo.\n' \
            "$SRV_ID" "$(date '+%Y-%m-%d')" "$ROOTPW" > "$SRV_PRIV/datos/ROOT-PASSWORD.txt" )
      fi
      done_list="$done_list$SRV_ID|$ISO_OUT|$DISK_TXT|$CERTS|$TIPO"$'\n'
      printf '  %s ISO de %s lista\n' "$OK" "$SRV_ID"
    else
      fail=1
    fi
  done
  [ "$pwmode" = 0 ] && ROOTPW=""

  printf '\n%s%s%s\n' "$G" "$LINE" "$N"
  if [ -n "$done_list" ]; then
    if [ "$n" = 1 ]; then printf '%s%sISO lista.%s\n\n' "$G" "$B" "$N"; else printf '%s%sISOs listas.%s\n\n' "$G" "$B" "$N"; fi
    local id iso dtxt c t anycert=0 anynode=0
    while IFS='|' read -r id iso dtxt c t; do
      [ -n "$id" ] || continue
      printf '  %s%s%s\n  %s%s%s\n' "$B" "$id" "$N" "$D" "${iso#"$(pwd)"/}" "$N"
      printf '    %s¡Borra el disco: %s!%s\n' "$Y" "$dtxt" "$N"
      [ "$c" = 1 ] && anycert=1; [ "$t" = nodo ] && anynode=1
    done <<EOF
$done_list
EOF
    echo
    [ "$pwmode" = 0 ] && printf '  %s Contraseña de root en privado/NN-nombre/datos/ROOT-PASSWORD.txt\n' "$WARN"
    [ "$anycert" = 1 ] && printf '  %s Las ISOs con certificados llevan tu clave privada: guarda el USB como una contraseña\n' "$WARN"
    printf '\n  %sSiguientes pasos%s\n' "$B" "$N"
    printf '  1. Graba cada ISO en un USB con balenaEtcher\n'
    printf '  2. Arranca cada servidor desde su USB → %sAutomated Installation%s\n' "$B" "$N"
    printf '  3. Espera 20-30 min y elige %sMi PC → Traer datos%s\n' "$B" "$N"
    [ "$anynode" = 1 ] && printf '  4. Con los nodos instalados: %sMi PC → Unir nodos al cluster%s\n' "$B" "$N"
  fi
  [ "$fail" = 1 ] && printf '\n  %s Alguna ISO no se pudo crear: mira los mensajes de arriba\n' "$KO"
  ROOTPW=""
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

# Bloque de ~/.ssh/config con todos los servidores. El 00 conserva los nombres cortos
# de siempre (ssh pve, ssh nginx, ssh defguard)
ssh_block() {
  local key="${SSH_PUB_PATH%.pub}" idl="" num tipo cl node ip pfx ngx dg id adm a
  [ -n "$SSH_PUB_PATH" ] && [ -f "$(expand_path "$key")" ] && idl="  IdentityFile $key"
  printf '%s\n' "# >>> pve-bootstrap >>>"
  all_info | while IFS='|' read -r num tipo cl node ip pfx ngx dg id adm; do
    [ -n "$num" ] || continue
    a=""; [ "$num" = 00 ] && a=" pve"
    printf 'Host %s%s\n  HostName %s\n  User root\n' "$node" "$a" "$ip"; [ -n "$idl" ] && printf '%s\n' "$idl"
    [ "$tipo" = nodo ] && continue
    a=""; [ "$num" = 00 ] && a=" nginx"
    printf 'Host nginx-%s%s\n  HostName %s\n  User root\n' "$node" "$a" "$ngx"; [ -n "$idl" ] && printf '%s\n' "$idl"
    a=""; [ "$num" = 00 ] && a=" defguard"
    printf 'Host defguard-%s%s\n  HostName %s\n  User %s\n' "$node" "$a" "$dg" "$adm"; [ -n "$idl" ] && printf '%s\n' "$idl"
  done
  printf '%s\n' "# <<< pve-bootstrap <<<"
}
ssh_block_now() { awk '/^# >>> pve-bootstrap >>>$/{p=1} p{print} /^# <<< pve-bootstrap <<<$/{p=0}' "$HOME/.ssh/config" 2>/dev/null; }

# Escribe (o actualiza) el bloque de pve-bootstrap en ~/.ssh/config
add_ssh_config() {
  local cfg="$HOME/.ssh/config" rest
  mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
  [ -f "$cfg" ] || : > "$cfg"
  # Lo que no es nuestro, tal cual (sin las líneas vacías del final)
  rest=$(awk '/^# >>> pve-bootstrap >>>$/{s=1} !s{l[++n]=$0; if ($0 != "") last=n} /^# <<< pve-bootstrap <<<$/{s=0}
              END{for (i = 1; i <= last; i++) print l[i]}' "$cfg")
  { [ -n "$rest" ] && printf '%s\n\n' "$rest"; ssh_block; } > "$cfg"
  chmod 600 "$cfg"
  printf '  %s ~/.ssh/config: ' "$OK"
  all_info | awk -F'|' '{printf "%sssh %s", (NR > 1 ? " · " : ""), $4} END {print ""}'
}

do_prep_pc() {
  CUR_SECTION=""; header
  printf '  %sPreparar mi PC%s\n\n' "$B" "$N"
  local have_cfg=0 f; f=$(env_files | head -1)
  [ -n "$f" ] && load_env "$f" && have_cfg=1
  local t=0 a=0 k=0 d=0 s=0
  has terraform && t=1; has ansible && a=1
  if has docker && docker info >/dev/null 2>&1; then d=1; fi
  { [ -n "$SSH_PUB_KEY" ] && [ "$SSH_PUB_KEY" != PENDIENTE ]; } || load_ssh_key
  [ "$SSH_PUB_KEY" != PENDIENTE ] && k=1
  [ "$have_cfg" = 1 ] && [ "$(ssh_block_now)" = "$(ssh_block)" ] && s=1
  mark "Terraform" "$t" "no instalado"
  mark "Ansible" "$a" "no instalado"
  mark "Clave SSH" "$k" "no encontrada"
  mark "Docker (para crear las ISOs)" "$d" "no instalado o no arrancado"
  mark "Accesos en ~/.ssh/config" "$s" "faltan o no están todos los servidores"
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
    else printf '  %s Los accesos SSH se añaden cuando tengas algún servidor\n' "$WARN"; fi
  fi
  [ "$d" = 1 ] || printf '  %s Docker lo instalas tú: Docker Desktop u OrbStack (Mac), Docker Desktop (Windows)\n' "$WARN"
  pause
}

# --- Traer datos de los servidores -------------------------------------------------------
# Elige un servidor de la lista (o todos los pendientes) → PICKED (archivos .env)
# pick_servers "título" "pendiente_si" : pendiente_si = datos | cluster
pick_servers() {
  local title="$1" what="$2" files=() opts=() pend=() f st
  PICKED=()
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    load_env "$f" nokey
    if [ "$what" = cluster ]; then
      [ "$TIPO" = nodo ] || continue
      if [ -f "$SRV_PRIV/datos/EN-CLUSTER" ]; then st="ya está en el cluster de $(env_id "$CLUSTER")"
      else st="se une al cluster de $(env_id "$CLUSTER")"; pend+=("$f"); fi
    else
      if [ -f "$SRV_PRIV/datos/INSTALACION-DATOS.md" ]; then st="datos traídos: los vuelvo a pedir"
      else st="pendiente · $PVE_IP"; pend+=("$f"); fi
    fi
    files+=("$f"); opts+=("$SRV_ID|$st")
  done < <(env_files)
  if [ ${#files[@]} = 0 ]; then
    if [ "$what" = cluster ]; then printf '  %s No hay ningún nodo: añade uno en %sServidores → Añadir servidor%s\n' "$WARN" "$B" "$N"
    else printf '  %s Aún no hay servidores\n' "$WARN"; fi
    pause; return 1
  fi
  if [ ${#files[@]} = 1 ]; then PICKED=("${files[0]}"); return 0; fi
  local first=()
  [ ${#pend[@]} -gt 1 ] && first=("Todos los pendientes|${#pend[@]} servidores, uno detrás de otro")
  menu "$title" "${first[@]}" "${opts[@]}" "Volver|al menú"
  local k="$MENU_RESULT" nf=${#first[@]}
  if [ "$k" -lt "$nf" ]; then PICKED=("${pend[@]}")
  elif [ "$k" -lt $((nf + ${#files[@]})) ]; then PICKED=("${files[$((k - nf))]}")
  else return 1; fi
}

do_fetch() {
  CUR_SECTION=""; header
  printf '  %sTraer datos de los servidores%s\n\n' "$B" "$N"
  has scp || { printf '  %s Falta scp (OpenSSH)\n' "$KO"; pause; return; }
  pick_servers "¿De qué servidor traigo los datos?" datos || return
  local f
  for f in "${PICKED[@]}"; do
    load_env "$f"; derive
    fetch_one || break
  done
  pause
}

# Trae /root/INSTALACION-DATOS.md del servidor cargado. Devuelve 1 si lo cancelas.
fetch_one() {
  printf '\n  %s%s%s\n' "$B" "$SRV_ID" "$N"
  mkdir -p "$SRV_PRIV/datos"; chmod 700 "$SRV_PRIV" "$SRV_PRIV/datos" 2>/dev/null
  local dest="$SRV_PRIV/datos/INSTALACION-DATOS.md" rel err
  rel="${dest#"$HL_DIR"/}"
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
      [ "$MENU_RESULT" = 0 ] || return 1
      ssh-keygen -R "$PVE_IP" >/dev/null 2>&1; continue
    fi
    if printf '%s' "$err" | grep -qi "no such file"; then
      # ¿Sigue el primer arranque, o ya terminó y el archivo se borró (ya lo trajiste)?
      local fb
      fb=$(ssh -o ConnectTimeout=10 -o BatchMode=yes "root@$PVE_IP" \
           'L=/var/log/pve-bootstrap.log; [ -f $L ] || { echo NOLOG; exit; }
            if tail -n 1 $L | grep -q "^Terminado"; then echo FIN; else grep "^==> " $L | tail -n 1 | cut -c14-; fi' 2>/dev/null)
      if [ "$fb" = FIN ]; then
        printf '\r\033[2K  %s El primer arranque ya terminó, pero el servidor ya no tiene el archivo.\n' "$WARN"
        if [ -f "$dest" ]; then
          printf '    %sLo trajiste antes y se borró de allí. Tu copia sigue en %sinfra/%s%s\n' "$D" "$B" "$rel" "$N"
          printf '    %s(Solo hay datos nuevos si reinstalas el servidor.)%s\n' "$D" "$N"
        else
          printf '    %sSi guardaste las contraseñas y el token en tu gestor de contraseñas, no hace falta nada.%s\n' "$D" "$N"
          printf '    %sSi no: cambia las contraseñas en el servidor (passwd) y crea otro token, o reinstálalo.%s\n' "$D" "$N"
        fi
        return 0
      fi
      every=30
      case "$fb" in
        NOLOG) msg="El primer arranque aún no ha empezado; espero..." ;;
        "")    msg="El servidor aún está con el primer arranque; espero a que termine..." ;;
        *)     msg="Primer arranque: $fb" ;;
      esac
    elif printf '%s' "$err" | grep -Eqi "no route to host|network is unreachable|host is down|timed out|connection refused|connection reset|connection closed"; then
      every=5; msg="Esperando a que el servidor responda...$hint"
    else
      printf '\r\033[2K  %s No pude conectar:\n%s\n' "$KO" "$(printf '%s' "$err" | sed 's/^/    /')"
      printf '%s' "$err" | grep -qi "permission denied" && \
        printf '    %s¿Está tu clave SSH cargada? (ssh-add -l)%s\n' "$D" "$N"
      return 0
    fi
    if [ "$waited" -ge "$limit" ]; then
      printf '\r\033[2K  %s Sigo sin poder traer los datos tras %s min.\n' "$KO" "$((limit / 60))"
      printf '    %sMira el progreso: ssh root@%s tail -f /var/log/pve-bootstrap.log%s\n' "$D" "$PVE_IP" "$N"
      return 0
    fi
    # Una sola línea: si no cabe se recorta (si salta de línea, \r ya no la borra y se repite)
    local tail_txt=" ($((waited / 60)) min · Ctrl+C para cancelar)" room
    term_size; room=$((TERM_COLS - 5 - ${#tail_txt}))
    [ "$room" -lt 10 ] && { tail_txt=""; room=$((TERM_COLS - 5)); }
    [ "${#msg}" -gt "$room" ] && msg="${msg:0:$((room - 1))}…"
    printf '\r\033[2K  %s %s%s%s%s' "$WARN" "$msg" "$D" "$tail_txt" "$N"
    sleep "$every"; waited=$((waited + every))
  done
  printf '\r\033[2K'
  chmod 600 "$dest"
  printf '  %s Copiado a tu ordenador: %sinfra/%s%s\n' "$OK" "$B" "$rel" "$N"
  # Un nodo recién instalado aún no está en el cluster
  rm -f "$SRV_PRIV/datos/EN-CLUSTER"
  if [ "$TIPO" = nodo ]; then
    printf '  %s Es un nodo: el token de Terraform es el de %s\n' "$OK" "$PRINCIPAL_ID"
  else
    local tok
    tok=$(sed -n 's/.*\(terraform@pve!tf=[A-Za-z0-9-]*\).*/\1/p' "$dest" | head -1)
    if [ -n "$tok" ]; then
      ( umask 077; printf '%s' "$tok" > "$SRV_PRIV/datos/proxmox_token" )
      printf '  %s Token de Terraform en %sinfra/privado/%s/datos/proxmox_token%s\n' "$OK" "$B" "$SRV_ID" "$N"
    else
      printf '  %s El archivo no trae token (mira la tabla de estado)\n' "$WARN"
    fi
  fi
  grep -q "Estado: Todo correcto" "$dest" && printf '  %s El primer arranque terminó sin fallos\n' "$OK" \
    || printf '  %s El primer arranque tuvo fallos: abre el archivo y mira la tabla\n' "$WARN"
  echo
  printf '  Ya tienes los datos en tu ordenador. En el servidor sigue quedando una copia\n'
  printf '  en %s/root/INSTALACION-DATOS.md%s, con todas las contraseñas en texto plano.\n\n' "$B" "$N"
  menu "¿Borro la copia del servidor?" "Sí, bórrala (Recommended)|ya tengo la mía en infra/privado/$SRV_ID/datos" "No|la dejo en el servidor"
  if [ "$MENU_RESULT" = 0 ]; then
    ssh -o ConnectTimeout=10 "root@$PVE_IP" 'shred -u /root/INSTALACION-DATOS.md 2>/dev/null || rm -f /root/INSTALACION-DATOS.md' \
      && printf '  %s Borrada del servidor. Tu copia sigue en infra/privado/%s/datos/\n' "$OK" "$SRV_ID"
  fi
  printf '\n  Ábrelo con: %scat %s%s\n' "$B" "$dest" "$N"
  printf '  %sPasa las contraseñas a tu gestor; el paso a paso de lo que falta está dentro.%s\n' "$D" "$N"
  [ "$TIPO" = nodo ] && printf '  %sSiguiente: Mi PC → Unir nodos al cluster%s\n' "$D" "$N"
  return 0
}

# --- Unir nodos al cluster -----------------------------------------------------------------
# Se hace desde tu PC y no en el primer arranque: unir un nodo es difícil de deshacer.
# El nodo se conecta al principal con tu clave SSH (reenvío del agente, ssh -A), así que
# no hace falta ninguna contraseña. Si tu agente pide confirmación (1Password, Bitwarden...), apruébalo.
SSH_OPTS="-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes"

do_cluster() {
  CUR_SECTION=""; header
  printf '  %sUnir nodos al cluster%s\n\n' "$B" "$N"
  has ssh || { printf '  %s Falta ssh (OpenSSH)\n' "$KO"; pause; return; }
  pick_servers "¿Qué nodo uno a su cluster?" cluster || return
  if ! ssh-add -l >/dev/null 2>&1; then
    printf '  %s Tu agente SSH no tiene claves (ssh-add -l). El nodo usa tu clave para entrar en el principal:\n' "$KO"
    printf '    %scarga tu clave (ssh-add, o activa el agente SSH de tu gestor de contraseñas) y vuelve.%s\n' "$D" "$N"
    pause; return
  fi
  local f list=""
  for f in "${PICKED[@]}"; do
    load_env "$f" nokey; derive
    list="$list    $SRV_ID ($PVE_IP) → cluster de $PRINCIPAL_ID"$'\n'
  done
  printf '  Voy a unir:\n%s\n' "$list"
  printf '  %s Cada nodo tiene que estar instalado y sin VMs ni contenedores.\n' "$WARN"
  printf '    %sSu configuración de Proxmox (/etc/pve) se sustituye por la del cluster;%s\n' "$D" "$N"
  printf '    %ssus discos extra se vuelven a añadir solos. Para separarlo después hay que reinstalarlo.%s\n\n' "$D" "$N"
  menu "¿Los uno?" "Sí, unirlos|uno detrás de otro" "No|volver al menú"
  [ "$MENU_RESULT" = 0 ] || return
  for f in "${PICKED[@]}"; do
    load_env "$f"; derive
    join_one || break
  done
  # Con 2 nodos, si se apaga uno el otro pierde el quórum y se bloquea
  if [ -f "$(env_file "$CLUSTER")" ]; then
    load_env "$(env_file "$CLUSTER")" nokey
    local total
    total=$(ssh $SSH_OPTS "root@$PVE_IP" "pvecm nodes 2>/dev/null | awk '\$1 ~ /^[0-9]+\$/' | wc -l" 2>/dev/null | tr -d ' ')
    if [ "$total" = 2 ]; then
      echo
      printf '  %s El cluster tiene 2 nodos: si uno se apaga, el otro se bloquea (sin quórum).\n' "$WARN"
      printf '    %sAñade un tercer nodo o un QDevice (cualquier equipo pequeño con corosync-qnetd).%s\n' "$D" "$N"
    fi
  fi
  pause
}

# Une el nodo cargado al cluster de su principal. Devuelve 1 si hay que parar.
join_one() {
  local nip="$PVE_IP" nnode="$NODE_NAME" nid="$SRV_ID" npriv="$SRV_PRIV" pf out
  printf '\n  %s%s%s → %s\n' "$B" "$nid" "$N" "$PRINCIPAL_ID"
  pf=$(env_file "$CLUSTER")
  [ -f "$pf" ] || { printf '  %s No existe %s\n' "$KO" "$pf"; return 1; }
  local pip pnode cname
  pip=$(load_env "$pf" nokey; echo "$PVE_IP"); pnode=$(load_env "$pf" nokey; echo "$NODE_NAME")
  cname=$(printf '%s' "$pnode" | cut -c1-15)

  # 1. Los dos responden
  if ! ssh $SSH_OPTS "root@$pip" true 2>/dev/null; then
    printf '  %s No puedo entrar en el principal (root@%s). ¿Está encendido? Prueba antes Traer datos.\n' "$KO" "$pip"; return 1
  fi
  if ! ssh $SSH_OPTS "root@$nip" true 2>/dev/null; then
    printf '  %s No puedo entrar en el nodo (root@%s). ¿Está instalado? Prueba antes Traer datos.\n' "$KO" "$nip"; return 1
  fi
  printf '  %s Conexión con %s y %s\n' "$OK" "$pip" "$nip"

  # 2. ¿Ya está dentro?
  if ssh $SSH_OPTS "root@$pip" "pvecm nodes 2>/dev/null" | awk '{print $3}' | grep -qx "$nnode"; then
    printf '  %s %s ya está en el cluster\n' "$OK" "$nnode"
    : > "$npriv/datos/EN-CLUSTER"; return 0
  fi
  if ssh $SSH_OPTS "root@$nip" "test -f /etc/pve/corosync.conf"; then
    printf '  %s %s ya está en OTRO cluster. Para cambiarlo hay que reinstalarlo.\n' "$KO" "$nnode"; return 1
  fi

  # 3. El nodo tiene que estar vacío
  out=$(ssh $SSH_OPTS "root@$nip" "qm list 2>/dev/null | tail -n +2; pct list 2>/dev/null | tail -n +2")
  if [ -n "$out" ]; then
    printf '  %s El nodo tiene VMs o contenedores; bórralos o muévelos antes:\n%s\n' "$KO" "$(printf '%s' "$out" | sed 's/^/    /')"
    return 1
  fi

  # 4. El cluster existe (si no, lo creo en el principal)
  if ! ssh $SSH_OPTS "root@$pip" "test -f /etc/pve/corosync.conf"; then
    printf '  %sCreando el cluster «%s» en %s...%s\n' "$D" "$cname" "$pnode" "$N"
    ssh $SSH_OPTS "root@$pip" "pvecm create '$cname'" >/dev/null 2>&1 \
      || { printf '  %s No pude crear el cluster (mira: ssh root@%s pvecm status)\n' "$KO" "$pip"; return 1; }
    printf '  %s Cluster «%s» creado en %s\n' "$OK" "$cname" "$pnode"
  fi

  # 5. Unir: el nodo entra en el principal por SSH con tu clave (ssh -A)
  printf '  %sUniendo %s (si tu agente SSH pide confirmación, apruébala)...%s\n' "$D" "$nnode" "$N"
  ssh -A $SSH_OPTS "root@$nip" "ssh $SSH_OPTS root@$pip true" >/dev/null 2>&1 \
    || { printf '  %s El nodo no puede entrar en el principal con tu clave (¿reenvío del agente bloqueado?)\n' "$KO"; return 1; }
  if ! out=$(ssh -A $SSH_OPTS "root@$nip" "pvecm add $pip --use_ssh 1" 2>&1); then
    printf '  %s pvecm add falló:\n%s\n' "$KO" "$(printf '%s' "$out" | tail -n 15 | sed 's/^/    /')"; return 1
  fi
  local i=0
  while [ "$i" -lt 24 ]; do
    ssh $SSH_OPTS "root@$pip" "pvecm nodes 2>/dev/null" | awk '{print $3}' | grep -qx "$nnode" && break
    sleep 5; i=$((i + 1))
  done
  [ "$i" -lt 24 ] || { printf '  %s %s no aparece en el cluster tras 2 min (mira: ssh root@%s pvecm status)\n' "$KO" "$nnode" "$pip"; return 1; }
  printf '  %s %s está en el cluster de %s\n' "$OK" "$nnode" "$pnode"

  # 6. Almacenamiento: la configuración del cluster es una sola. Los datosN del principal
  # pasan a ser solo suyos, y los discos extra del nodo se añaden como datosN-<nodo>
  out=$(ssh $SSH_OPTS "root@$nip" "PNODE='$pnode' NNODE='$nnode' bash -s" <<'REMOTO' 2>&1
set -u
cfg=/etc/pve/storage.cfg
# datosN sin "nodes": eran del principal (al unirse, el nodo los vería como suyos)
for id in $(awk '/^[^[:space:]]/ {if (id != "" && !nodes) print id; id=""}
                 /^dir: datos[0-9]+$/ {id=$2; nodes=0; next}
                 id != "" && /^[[:space:]]+nodes / {nodes=1}
                 END {if (id != "" && !nodes) print id}' "$cfg"); do
  pvesm set "$id" --nodes "$PNODE" && echo "OK $id solo en $PNODE"
done
low=$(printf '%s' "$NNODE" | tr 'A-Z' 'a-z')
for path in $(awk '$2 ~ "^/mnt/datos[0-9]+$" {print $2}' /etc/fstab); do
  name="${path##*/}-$low"
  grep -q "^dir: $name\$" "$cfg" && continue
  pvesm add dir "$name" --path "$path" --nodes "$NNODE" --is_mountpoint yes \
    --content images,rootdir,iso,vztmpl,backup,snippets && echo "OK $name ($path) en $NNODE"
done
REMOTO
)
  printf '%s\n' "$out" | sed -n 's/^OK \(.*\)/  '"$OK"' Almacenamiento: \1/p'
  printf '%s\n' "$out" | grep -v '^OK ' | grep -q . && printf '  %s Revisa los almacenamientos:\n%s\n' "$WARN" "$(printf '%s' "$out" | grep -v '^OK ' | sed 's/^/    /')"
  : > "$npriv/datos/EN-CLUSTER"
  printf '  %s Listo. Desde ahora %s se gestiona con terraform/%s (node_name = "%s")\n' "$OK" "$nnode" "$PRINCIPAL_ID" "$nnode"
  return 0
}

# --- Programa principal ---------------------------------------------------------------
main() {
  detect_os
  check_tools
  if [ -n "$CONFIG_ARG" ] && [ -z "$(env_num "$CFG_FILE")" ]; then
    die "El archivo tiene que llamarse pve-bootstrap.env (servidor 00) o pve-bootstrap-01.env, -02.env..."
  fi
  # --solo-config: valida y genera infra/ (todos los .env, o el de --config), sin ISO
  if [ "$SOLO_CONFIG" = 1 ]; then
    CUR_SECTION=""; header
    if [ -n "$CONFIG_ARG" ]; then
      [ -f "$CFG_FILE" ] || die "No existe $CFG_FILE"
      generate_from_files "$CFG_FILE"; exit $?
    fi
    local all=() f
    while IFS= read -r f; do [ -n "$f" ] && all+=("$f"); done < <(env_files)
    [ ${#all[@]} -gt 0 ] || die "No hay ningún .env (copia pve-bootstrap.env.example a pve-bootstrap.env y rellénalo)."
    generate_from_files "${all[@]}"; exit $?
  fi
  # --config: valida el archivo, genera su carpeta y crea su ISO
  if [ -n "$CONFIG_ARG" ]; then
    [ -f "$CFG_FILE" ] || die "No existe $CFG_FILE (copia pve-bootstrap.env.example a pve-bootstrap.env y rellénalo)."
    CUR_SECTION=""; header
    generate_from_files "$CFG_FILE" || exit 1
    make_isos "$CFG_FILE"; exit 0
  fi
  alt_on
  if [ "$MODE" = auto ]; then MODE=""; do_add auto; fi
  while :; do
    CUR_SECTION=""; header
    show_status
    menu "¿Qué quieres hacer?" \
      "Servidores|añadir, editar y crear las ISOs" \
      "Mi PC|preparar, traer datos y unir nodos" \
      "Salir|"
    case "$MENU_RESULT" in
      0) menu_servidores ;;
      1) menu_mipc ;;
      *) alt_off; exit 0 ;;
    esac
  done
}

# Submenús del menú principal. "Volver" (o cualquier otra salida) regresa al principal
menu_servidores() {
  CUR_SECTION=""; header
  show_status
  menu "¿Qué hago?" \
    "Añadir servidor|independiente o nodo de un cluster; guardo y creo su ISO" \
    "Editar un servidor|vuelvo a preguntar con sus datos y rehago su ISO" \
    "Crear ISOs desde los .env|valido todos y creo las que elijas" \
    "Volver|al menú principal"
  case "$MENU_RESULT" in
    0) do_add ;;
    1) do_edit ;;
    2) do_isos ;;
  esac
}

menu_mipc() {
  CUR_SECTION=""; header
  show_status
  menu "¿Qué hago?" \
    "Preparar mi PC|Terraform, Ansible, SSH" \
    "Traer datos|contraseñas y token de cada servidor tras instalar" \
    "Unir nodos al cluster|cada nodo con su servidor principal" \
    "Volver|al menú principal"
  case "$MENU_RESULT" in
    0) do_prep_pc ;;
    1) do_fetch ;;
    2) do_cluster ;;
  esac
}

main "$@"
