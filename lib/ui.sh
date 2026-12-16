# shellcheck shell=bash
# =============================================================================
#  lib/ui.sh — Pantalla: colores, pantalla alternativa, salida, cabecera, menús y preguntas
#  Lo carga pve-bootstrap.sh; no se ejecuta solo.
#
#  El mismo tema que el instalador de orquesta-core: acento dorado, preguntas en verde lima, ok verde, avisos
#  naranja, errores rojo y grises para lo secundario; el nombre con degradado verde → amarillo que se descifra la
#  primera vez. Se adapta al ancho: en una terminal angosta la descripción de la opción marcada va debajo del menú.
#  PVE_NO_ANIM=1 (o --simple) quita la animación.
# =============================================================================

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  # G ok · R error · Y acento · L preguntas · MU y SO grises · DESC descripción · BR la raya · WN avisos
  G=$'\033[38;5;77m'; R=$'\033[38;5;203m'; Y=$'\033[38;5;220m'; B=$'\033[1m'; D=$'\033[2m'; N=$'\033[0m'
  L=$'\033[38;5;149m'; MU=$'\033[38;5;245m'; SO=$'\033[38;5;239m'; DESC=$'\033[38;5;252m'; BR=$'\033[38;5;107m'; WN=$'\033[38;5;208m'
  TTY=1
else
  G=""; R=""; Y=""; B=""; D=""; N=""; L=""; MU=""; SO=""; DESC=""; BR=""; WN=""
  TTY=0
fi
OK="${G}✔${N}"; KO="${R}✖${N}"; WARN="${WN}!${N}"

# Ancho de la cabecera y de la raya: el de la terminal (term_size, más abajo), entre 20 y 72.
set_cols() {
  term_size
  cols=$((TERM_COLS - 1)); [ "$cols" -gt 72 ] && cols=72; [ "$cols" -lt 20 ] && cols=20
  LINE=$(printf '%*s' "$cols" '' | sed 's/ /─/g')
}

ALT=0
# Pantalla alternativa (como vim o less): al redibujar no se acumulan copias en el historial
alt_on()  { [ "$TTY" = 1 ] && [ "$SIMPLE" != 1 ] && [ "$ALT" = 0 ] && { printf '\033[?1049h\033[H'; ALT=1; }; }
alt_off() { [ "$ALT" = 1 ] && { printf '\033[?1049l'; ALT=0; }; }
cleanup() {
  [ "$TTY" = 1 ] && printf '\033[?25h\033[?7h'   # cursor y salto de línea automático, aunque se corte a mitad de algo
  alt_off
}
trap cleanup EXIT
trap 'alt_off; printf "\n%s Cancelado.\n" "$KO"; exit 130' INT

die() { [ "$TTY" = 1 ] && printf '\033[?25h\033[?7h'; alt_off; printf '\n'; wrap 4 "  $KO " "$1"; exit 1; }

# Lee una línea; si se acaba la entrada, sale en vez de quedarse en bucle
readline() { IFS= read -r "$1" || die "Entrada cerrada. Saliendo."; }

SECTIONS="servidores · mi pc"
CONFIG_SECTIONS="red servidor servicios dominios vpn usuario"
CUR_SECTION=""

clear_screen() { [ "$TTY" = 1 ] && printf '\033[H\033[2J'; }

# ── cabecera ──
#   pve-bootstrap  Proxmox + Defguard + Terraform        v3.0
#   ● macOS 27.2 · bash 5.3 · herramientas OK
#   ────────────────────────────────────────────────────────────
#   ❯ servidores · mi pc
GRAD=(41 77 113 149 185 221)   # degradado verde → amarillo
TITLE="pve-bootstrap"
NOISE='01#$%&*+=<>?/|{}[]~^:;'
HEADER_ANIM=1                  # la animación solo la primera vez
# El nombre con degradado; las letras alrededor de la posición $1 brillan (barrido de luz).
_title() {
  local hi=${1:--9} n=${#TITLE} i=0 col
  [ "$TTY" = 1 ] || { printf '%s' "$TITLE"; return; }
  while [ $i -lt $n ]; do
    if [ $i -ge $((hi - 1)) ] && [ $i -le $((hi + 1)) ]; then col=230; else col=${GRAD[$(( i * 6 / n ))]}; fi
    printf '\033[1;38;5;%sm%s' "$col" "${TITLE:$i:1}"; i=$((i + 1))
  done
  printf '%s' "$N"
}
# Descifrándose: las primeras $1 letras ya están; el resto es ruido verde.
_title_dec() {
  local k=$1 n=${#TITLE} i=0
  while [ $i -lt $n ]; do
    if [ $i -lt $k ]; then printf '\033[1;38;5;%sm%s' "${GRAD[$(( i * 6 / n ))]}" "${TITLE:$i:1}"
    else printf '\033[38;5;%sm%s' "$(( RANDOM % 2 ? 41 : 77 ))" "${NOISE:$(( RANDOM % ${#NOISE} )):1}"; fi
    i=$((i + 1))
  done
  printf '%s' "$N"
}
_header_anim() { [ "$HEADER_ANIM" = 1 ] && [ "$TTY" = 1 ] && [ "$SIMPLE" != 1 ] && [ -z "${PVE_NO_ANIM:-}" ]; }

header() {
  clear_screen
  set_cols
  local tools_txt="herramientas OK" sub="  Proxmox + Defguard + Terraform" right="v$VERSION" env pad f i
  [ "$TOOLS_OK" = 1 ] || tools_txt="con avisos"
  pad=$(( cols - ${#TITLE} - ${#sub} - ${#right} ))
  if [ "$pad" -lt 2 ]; then sub=""; pad=$(( cols - ${#TITLE} - ${#right} )); fi
  [ "$pad" -lt 1 ] && { right=""; pad=1; }
  env="$OS_NAME · bash $BASH_SHORT · $tools_txt"; env=$(cut_chars "$env" $((cols - 2)))
  if _header_anim; then
    HEADER_ANIM=0
    # Sin salto de línea automático mientras se anima: si un cuadro se pasara del ancho, la terminal lo partiría en
    # dos renglones y el barrido (que sube 3 renglones) pintaría el nombre encima de la línea del sistema.
    printf '\033[?25l\033[?7l'
    f=0; while [ $f -le ${#TITLE} ]; do printf '\r'; _title_dec $f; sleep 0.012; f=$((f + 1)); done
    printf '\r%s%s%s%s%*s%s%s%s\n' "$(_title)" "$MU" "$sub" "$N" "$pad" '' "$SO" "$right" "$N"
    printf '%s●%s %s%s%s\n' "$G" "$N" "$D" "$env" "$N"
    printf '%s%s%s\n' "$BR" "$LINE" "$N"
    i=-2; while [ $i -le 15 ]; do printf '\033[3A\r'; _title $i; printf '\033[3B\r'; sleep 0.014; i=$((i + 2)); done
    printf '\033[3A\r'; _title; printf '\033[3B\r\033[?7h\033[?25h'
  else
    printf '%s%s%s%s%*s%s%s%s\n' "$(_title)" "$MU" "$sub" "$N" "$pad" '' "$SO" "$right" "$N"
    printf '%s●%s %s%s%s\n' "$G" "$N" "$D" "$env" "$N"
    printf '%s%s%s\n' "$BR" "$LINE" "$N"
  fi
  local s out="${SRV_ID:+$SRV_ID · }" sep="" list="$SECTIONS"
  [ -n "$CUR_SECTION" ] && list="$CONFIG_SECTIONS"
  [ -z "$CUR_SECTION" ] && { printf '%s❯%s %s%s%s\n\n' "$Y" "$N" "$MU" "$SECTIONS" "$N"; return; }
  for s in $list; do
    if [ "$s" = "$CUR_SECTION" ]; then out="$out$sep${N}${Y}${B}$s${N}${MU}"
    else out="$out$sep$s"; fi
    sep=" · "
  done
  printf '%s❯%s %s%s%s\n\n' "$Y" "$N" "$MU" "$out" "$N"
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
  printf '%s>_%s %s%s%s\n' "$L" "$N" "$B" "$q" "$N"
  for ((i = 0; i < n; i++)); do
    printf '  %s%d)%s %s  %s%s%s\n' "$Y" $((i + 1)) "$N" "$(pad "${opts[$i]%%|*}" "$w")" "$SO" "${opts[$i]#*|}" "$N"
  done
  while :; do
    printf '%s❯%s Número %s›%s ' "$Y" "$N" "$D" "$N"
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
  if [ $((n + 4)) -gt "$TERM_ROWS" ]; then
    # No cabe a lo alto: menú con números (no se redibuja, no se puede descuadrar)
    SIMPLE=1 menu "$q" "${opts[@]}"; return
  fi
  # narrow: en una terminal angosta la descripción de la marcada va debajo (un renglón en blanco y el texto);
  # h = renglones que ocupa el menú
  local labels=() descs=() rows0="$TERM_ROWS" cols0="$TERM_COLS" rc narrow=0 h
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
  narrow=0; [ "$TERM_COLS" -lt 60 ] && narrow=1
  h=$((n + 2 * narrow))
  # 2 del "❯ " delante + 2 de separación detrás (se imprimen aunque no haya descripción)
  [ $((2 + lw + 2)) -gt "$avail" ] && lw=$((avail - 4))
  [ "$lw" -lt 1 ] && lw=1
  dmax=$((avail - 2 - lw - 2))
  for ((i = 0; i < n; i++)); do
    labels[$i]=$(pad "$(cut_chars "${opts[$i]%%|*}" "$lw")" "$lw")
    if [ "$narrow" = 1 ]; then descs[$i]=$(cut_chars "${opts[$i]#*|}" $((avail - 4)))
    elif [ "$dmax" -ge 4 ]; then descs[$i]=$(cut_chars "${opts[$i]#*|}" "$dmax"); else descs[$i]=""; fi
  done
}

_menu_start() {
  local keys="↑↓ mover · enter elegir"
  [ $(( ${#q} + ${#keys} + 6 )) -gt "$TERM_COLS" ] && keys="↑↓ · enter"
  [ $(( ${#q} + ${#keys} + 6 )) -gt "$TERM_COLS" ] && keys=""
  printf '%s>_%s %s%s%s  %s%s%s\n' "$L" "$N" "$B" "$q" "$N" "$D" "$keys" "$N"
  printf '\033[?25l'
  _menu_fit
  # Reservo las líneas del menú ANTES de dibujar: si el terminal tiene que desplazarse,
  # lo hace ahora, y al redibujar el cursor siempre puede volver al principio del menú
  for ((i = 0; i < h; i++)); do printf '\n'; done
  printf '\033[%dA' "$h"
}

_menu_draw() {
  for ((i = 0; i < n; i++)); do
    if [ "$narrow" = 1 ]; then
      if [ $i -eq $sel ]; then printf '\r\033[2K%s❯ %s%s%s\n' "$Y" "$B" "${labels[$i]}" "$N"
      else printf '\r\033[2K  %s%s%s\n' "$MU" "${labels[$i]}" "$N"; fi
    elif [ $i -eq $sel ]; then
      printf '\r\033[2K%s❯ %s%s%s  %s%s%s\n' "$Y" "$B" "${labels[$i]}" "$N" "$L" "${descs[$i]}" "$N"
    else
      printf '\r\033[2K  %s%s%s  %s%s%s\n' "$MU" "${labels[$i]}" "$N" "$SO" "${descs[$i]}" "$N"
    fi
  done
  # Angosta: la descripción de la marcada, separada por un renglón en blanco y en gris claro
  [ "$narrow" = 1 ] && printf '\r\033[2K\n\r\033[2K  %s%s%s\n' "$DESC" "${descs[$sel]}" "$N"
  return 0
}

_menu_redraw() {
  # Si el terminal cambió de tamaño, lo que había en pantalla puede haberse recolocado
  # y ya no sé dónde empieza el menú: limpio y lo dibujo de nuevo arriba del todo
  term_size
  if [ "$TERM_ROWS" != "$rows0" ] || [ "$TERM_COLS" != "$cols0" ]; then
    rows0="$TERM_ROWS"; cols0="$TERM_COLS"
    if [ $((n + 4)) -gt "$TERM_ROWS" ]; then
      printf '\033[H\033[2J\033[?25h'; SIMPLE=1 menu "$q" "${opts[@]}"; return 1
    fi
    printf '\033[H\033[2J'; _menu_start
  else
    printf '\033[%dA' "$h"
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

# ── textos largos ──
# vlen texto: columnas que ocupa (sin los códigos de color; ñ y tildes cuentan 1).
vlen() {
  local t=$1
  case $t in *$'\033'*) t=$(printf '%s' "$t" | sed $'s/\033\\[[0-9;]*m//g') ;; esac
  case $t in *[![:print:]]*|*[$'\200'-$'\377']*) printf '%s' "$t" | LC_ALL=C tr -d '\200-\277' | wc -c | tr -d ' ' ;;
    *) printf '%s' "${#t}" ;; esac
}
# wrap SANGRÍA PREFIJO TEXTO: prefijo + texto partido por palabras al ancho de la terminal; los renglones siguientes
# llevan SANGRÍA espacios. Sin terminal, una sola línea (para los logs y la prueba rápida).
wrap() {
  local ind=$1 pre=$2 rest=$3 w word line len wl n=0 sp
  if [ "$TTY" != 1 ]; then printf '%s%s\n' "$pre" "$rest"; return; fi
  term_size; w=$((TERM_COLS - 1)); [ "$w" -lt $((ind + 12)) ] && w=$((ind + 12))
  sp=$(printf '%*s' "$ind" '')
  line=$pre; len=$(vlen "$pre")
  while [ -n "$rest" ]; do
    word=${rest%% *}
    if [ "$word" = "$rest" ]; then rest=""; else rest=${rest#* }; fi
    [ -n "$word" ] || continue
    wl=$(vlen "$word")
    if [ $n -gt 0 ] && [ $((len + 1 + wl)) -gt "$w" ]; then printf '%s\n' "$line"; line="$sp$word"; len=$((ind + wl))
    elif [ $n = 0 ]; then line="$line$word"; len=$((len + wl))
    else line="$line $word"; len=$((len + 1 + wl)); fi
    n=$((n + 1))
  done
  printf '%s\n' "$line"
}
# say / good / warn / bad TEXTO: mensajes partidos al ancho (para usar en los demás archivos de lib/).
say()  { wrap 2 "  " "$1"; }
good() { wrap 4 "  $OK " "$1"; }
warn() { wrap 4 "  $WARN " "$1"; }
bad()  { wrap 4 "  $KO " "$1"; }

# ask VAR "Pregunta" "defecto" validador [siempre_preguntar] [permite_vacío]
# Si la pregunta no cabe en un renglón, va arriba partida y la respuesta se escribe debajo, tras ›.
ask() {
  local var="$1" q="$2" def="$3" val="$4" must="${5:-0}" blank="${6:-0}" ans
  [ "$def" = "PENDIENTE" ] && def=""
  if [ "$MODE" = auto ] && [ "$must" != 1 ] && [ -n "$def" ]; then
    printf -v "$var" '%s' "$def"
    printf '  %s %s %s%s%s\n' "$OK" "$(pad "$q" 36)" "$D" "$def" "$N"
    return
  fi
  while :; do
    local full="$q"
    if [ -n "$def" ]; then full="$q $D($def)$N"
    elif [ "$blank" = 1 ]; then full="$q $D(vacío = PENDIENTE)$N"; fi
    term_size
    if [ "$TTY" = 1 ] && [ $(( $(vlen "$full") + 12 )) -gt "$TERM_COLS" ]; then
      wrap 3 "$L>_$N " "$full"; printf '   %s›%s ' "$D" "$N"
    else printf '%s>_%s %s %s›%s ' "$L" "$N" "$full" "$D" "$N"; fi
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

mark() { if [ "$2" = 1 ]; then wrap 4 "  $OK " "$1"; else wrap 4 "  $WARN " "$1  $MU$3$N"; fi; }

pause() { printf '\n%sPulsa Enter para volver al menú%s ' "$D" "$N"; local x; readline x; }

# Cuadro $1 del spinner de puntos (el de orquesta-core).
spin_frame() { local fr=(⣾ ⣽ ⣻ ⢿ ⡿ ⣟ ⣯ ⣷); printf '%s' "${fr[$(( $1 % 8 ))]}"; }

# Repite un comando hasta que funcione o pase el tiempo, con un aviso que se actualiza.
#   wait_until SEGUNDOS_MAX CADA "mensaje" comando...
wait_until() {
  local max="$1" every="$2" msg="$3" t=0; shift 3
  while ! "$@" >/dev/null 2>&1; do
    if [ "$t" -ge "$max" ]; then printf '\r\033[2K'; return 1; fi
    term_size   # una sola línea que se reescribe: recortada al ancho para que nunca salte de renglón
    printf '\r\033[2K  %s%s%s %s %s(%s s · Ctrl+C para cancelar)%s' "$Y" "$(spin_frame "$t")" "$N" "$(cut_chars "$msg" $((TERM_COLS - 36)))" "$SO" "$t" "$N"
    sleep "$every"; t=$((t + every))
  done
  [ "$t" -gt 0 ] && printf '\r\033[2K'
  return 0
}

row() { local v="$2" c="$N"; [ "$v" = PENDIENTE ] && c="$Y"; printf '  %s %s%s%s\n' "$(pad "$1" 24)" "$c" "$v" "$N"; }

# Ancho y raya iniciales (header los recalcula en cada pantalla).
set_cols
