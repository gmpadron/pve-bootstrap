# shellcheck shell=bash
# =============================================================================
#  lib/ui.sh — Pantalla: colores, pantalla alternativa, salida, cabecera, menús y preguntas
#  Lo carga pve-bootstrap.sh; no se ejecuta solo.
# =============================================================================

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

ALT=0
# Pantalla alternativa (como vim o less): al redibujar no se acumulan copias en el historial
alt_on()  { [ "$TTY" = 1 ] && [ "$SIMPLE" != 1 ] && [ "$ALT" = 0 ] && { printf '\033[?1049h\033[H'; ALT=1; }; }
alt_off() { [ "$ALT" = 1 ] && { printf '\033[?1049l'; ALT=0; }; }
cleanup() {
  [ "$TTY" = 1 ] && printf '\033[?25h'
  alt_off
}
trap cleanup EXIT
trap 'alt_off; printf "\n%s Cancelado.\n" "$KO"; exit 130' INT

die() { [ "$TTY" = 1 ] && printf '\033[?25h'; alt_off; printf '\n%s %s\n' "$KO" "$1"; exit 1; }

# Lee una línea; si se acaba la entrada, sale en vez de quedarse en bucle
readline() { IFS= read -r "$1" || die "Entrada cerrada. Saliendo."; }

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
  local n=$# i w=0 lbl
  local opts=("$@")
  for i in "${opts[@]}"; do lbl="${i%%|*}"; [ ${#lbl} -gt $w ] && w=${#lbl}; done
  if [ "$SIMPLE" = 1 ]; then menu_numbers; else menu_arrows; fi
}

# Menú con números (Windows, sin terminal, o si el menú no cabe a lo alto).
# Usa q, n, w y opts de menu().
menu_numbers() {
  local i key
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
}

# Menú con flechas. Usa q, n, w y opts de menu(); _menu_* usan además sus variables locales.
menu_arrows() {
  local i sel=0 key rest
  # El menú se redibuja subiendo el cursor n líneas. Para que eso funcione, cada opción
  # tiene que ocupar exactamente UNA línea: si alguna se parte en dos, o el menú no cabe
  # a lo alto, el cursor no vuelve al principio y el menú se va repitiendo hacia abajo.
  term_size
  if [ $((n + 2)) -gt "$TERM_ROWS" ]; then
    # No cabe a lo alto: menú con números (no se redibuja, no se puede descuadrar)
    SIMPLE=1 menu "$q" "${opts[@]}"; return
  fi
  local labels=() descs=() rows0="$TERM_ROWS" cols0="$TERM_COLS" rc
  _menu_start
  _menu_draw
  while :; do
    # bash 4+: espera como mucho 1 s para notar cambios de tamaño sin pulsar nada.
    # bash 3.2 no distingue el timeout del fin de entrada, así que ahí espera a una tecla.
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
      IFS= read -rsn1 -t 1 key; rc=$?
      if [ "$rc" -gt 128 ]; then _menu_redraw || return 0; continue; fi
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
      [1-9]) if [ "$key" -le "$n" ]; then sel=$((key - 1)); _menu_redraw || return 0; break; fi ;;
      '') break ;;
    esac
    _menu_redraw || return 0
  done
  printf '\033[?25h'
  MENU_RESULT=$sel
}

_menu_fit() {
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

_menu_start() {
  printf '%s?%s %s%s%s  %s↑↓ mover · enter elegir%s\n' "$G" "$N" "$B" "$q" "$N" "$D" "$N"
  printf '\033[?25l'
  _menu_fit
  # Reservo las líneas del menú ANTES de dibujar: si el terminal tiene que desplazarse,
  # lo hace ahora, y al redibujar el cursor siempre puede volver al principio del menú
  for ((i = 0; i < n; i++)); do printf '\n'; done
  printf '\033[%dA' "$n"
}

_menu_draw() {
  for ((i = 0; i < n; i++)); do
    if [ $i -eq $sel ]; then
      printf '\r\033[2K%s❯ %s%s%s  %s%s%s\n' "$Y" "$B" "${labels[$i]}" "$N" "$G" "${descs[$i]}" "$N"
    else
      printf '\r\033[2K  %s  %s%s%s\n' "${labels[$i]}" "$D" "${descs[$i]}" "$N"
    fi
  done
}

_menu_redraw() {
  # Si el terminal cambió de tamaño, lo que había en pantalla puede haberse recolocado
  # y ya no sé dónde empieza el menú: limpio y lo dibujo de nuevo arriba del todo
  term_size
  if [ "$TERM_ROWS" != "$rows0" ] || [ "$TERM_COLS" != "$cols0" ]; then
    rows0="$TERM_ROWS"; cols0="$TERM_COLS"
    if [ $((n + 2)) -gt "$TERM_ROWS" ]; then
      printf '\033[H\033[2J\033[?25h'; SIMPLE=1 menu "$q" "${opts[@]}"; return 1
    fi
    printf '\033[H\033[2J'; _menu_start
  else
    printf '\033[%dA' "$n"
  fi
  _menu_draw
}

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

mark() { if [ "$2" = 1 ]; then printf '  %s %s\n' "$OK" "$1"; else printf '  %s %s  %s%s%s\n' "$WARN" "$1" "$D" "$3" "$N"; fi; }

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

row() { local v="$2" c="$N"; [ "$v" = PENDIENTE ] && c="$Y"; printf '  %s %s%s%s\n' "$(pad "$1" 24)" "$c" "$v" "$N"; }
