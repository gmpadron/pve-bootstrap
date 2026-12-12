#!/bin/bash
# =============================================================================
#  elegir-disco.sh — se instala DENTRO del instalador de Proxmox (lo mete
#  pve-bootstrap.sh al crear la ISO) en lugar de /usr/bin/proxmox-fetch-answer.
#
#  1. Ejecuta el proxmox-fetch-answer original (renombrado a .real)
#  2. Si la respuesta pide el disco "PVEBOOTSTRAP-MAX" o "PVEBOOTSTRAP-MIN",
#     mira los discos del servidor y pone el mayor o el menor.
#     Si hay varios del mismo tamaño, se queda con el primero que encuentra
#     (orden de /sys/block: nvme0n1, nvme1n1, sda, sdb...).
#     Ignora: USB, extraíbles, lectores, discos virtuales y el propio pendrive.
#  3. Si la respuesta pide la red "PVEBOOTSTRAP-NIC" (MAC automática), pone
#     la MAC de la tarjeta física que tiene el cable conectado.
#  4. Devuelve la respuesta al instalador, que sigue normalmente.
#
#  Si no encuentra ningún disco válido, falla ANTES de tocar nada.
#  Registro: /tmp/pve-bootstrap-disco.log (y en pantalla). Disco y red.
# =============================================================================
REAL="${PVEBOOTSTRAP_REAL:-/usr/bin/proxmox-fetch-answer.real}"
SYSBLOCK="${PVEBOOTSTRAP_SYSBLOCK:-/sys/block}"
SYSNET="${PVEBOOTSTRAP_SYSNET:-/sys/class/net}"
LOG=/tmp/pve-bootstrap-disco.log
MIN_BYTES=$((16 * 1024 * 1024 * 1024))   # descarta discos de menos de 16 GiB

log() { echo "pve-bootstrap: $*" >&2; echo "$*" >> "$LOG"; }

ans=$("$REAL" "$@"); rc=$?
[ $rc -eq 0 ] || exit $rc

# --- Red: MAC automática = la tarjeta con el cable conectado ------------------
# answer.toml lleva filter.ID_NET_NAME_MAC = "*PVEBOOTSTRAP-NIC"; aquí se cambia
# por la MAC de la primera tarjeta física con enlace (cable). Si ninguna tiene
# enlace, se deja "*" (la primera que encuentre el instalador), como antes.
if [ "${ans#*PVEBOOTSTRAP-NIC}" != "$ans" ]; then
  nics=""
  for p in "$SYSNET"/*; do
    n="${p##*/}"
    [ "$n" = lo ] && continue
    [ -e "$p/device" ] || continue                       # virtual (bridge, bond, veth...)
    { [ -e "$p/wireless" ] || [ -e "$p/phy80211" ]; } && continue   # wifi
    nics="$nics $n"
  done
  # Las tarjetas apagadas no informan del cable: las enciendo y espero un poco
  woke=0
  for n in $nics; do
    if [ "$(cat "$SYSNET/$n/operstate" 2>/dev/null)" = down ]; then
      ip link set dev "$n" up 2>/dev/null && woke=1
    fi
  done
  [ "$woke" = 1 ] && sleep "${PVEBOOTSTRAP_NIC_WAIT:-5}"
  nic=""; mac=""
  for n in $nics; do
    if [ "$(cat "$SYSNET/$n/carrier" 2>/dev/null)" = 1 ]; then
      log "  red $n: cable conectado"
      if [ -z "$nic" ]; then
        nic="$n"; mac=$(tr 'A-F' 'a-f' < "$SYSNET/$n/address" | tr -d ':')
      fi
    else
      log "  red $n: sin cable"
    fi
  done
  if [ -n "$mac" ]; then
    log "Red elegida: $nic ($mac)"
    ans="${ans//PVEBOOTSTRAP-NIC/$mac}"
  else
    log "AVISO: ninguna tarjeta tiene cable; uso la primera que encuentre el instalador"
    ans="${ans//PVEBOOTSTRAP-NIC/}"
  fi
fi

case "$ans" in
  *PVEBOOTSTRAP-MAX*) mode=max; marker=PVEBOOTSTRAP-MAX ;;
  *PVEBOOTSTRAP-MIN*) mode=min; marker=PVEBOOTSTRAP-MIN ;;
  *) printf '%s\n' "$ans"; exit 0 ;;      # disco fijo: no toco nada
esac

# Disco desde el que arrancó el instalador (el pendrive), para excluirlo
bootdisk=""
src=$(awk '$3 == "iso9660" {print $1; exit}' /proc/mounts 2>/dev/null)
if [ -n "$src" ]; then
  b=$(basename "$(readlink -f "$src")")
  if [ -e "/sys/class/block/$b/partition" ]; then
    b=$(basename "$(readlink -f "/sys/class/block/$b/..")")
  fi
  bootdisk="$b"
fi

best=""; best_size=0
log "Buscando el disco $( [ "$mode" = max ] && echo MAYOR || echo MENOR ) (arranque: ${bootdisk:-desconocido})"
for d in "$SYSBLOCK"/*; do
  n="${d##*/}"
  case "$n" in
    loop*|ram*|sr*|zram*|dm-*|md*|fd*|nbd*|mmcblk*boot*|mmcblk*rpmb) continue ;;
  esac
  [ "$n" = "$bootdisk" ] && { log "  $n: pendrive de arranque, lo ignoro"; continue; }
  [ "$(cat "$d/removable" 2>/dev/null)" = 1 ] && { log "  $n: extraíble, lo ignoro"; continue; }
  case "$(readlink -f "$d")" in */usb*) log "  $n: USB, lo ignoro"; continue ;; esac
  sectors=$(cat "$d/size" 2>/dev/null); [ -n "$sectors" ] || continue
  bytes=$((sectors * 512))
  [ "$bytes" -ge "$MIN_BYTES" ] || { log "  $n: $((bytes / 1073741824)) GiB, demasiado pequeño"; continue; }
  log "  $n: $((bytes / 1073741824)) GiB"
  # Solo cambia si es estrictamente mayor/menor: con empate gana el primero
  if [ -z "$best" ] || { [ "$mode" = max ] && [ "$bytes" -gt "$best_size" ]; } \
                    || { [ "$mode" = min ] && [ "$bytes" -lt "$best_size" ]; }; then
    best="$n"; best_size="$bytes"
  elif [ "$bytes" -eq "$best_size" ]; then
    log "  $n: mismo tamaño que $best, me quedo con $best (el primero)"
  fi
done

if [ -z "$best" ]; then
  log "ERROR: no encuentro ningún disco interno válido. No se instala nada."
  exit 1
fi

log "Elegido: $best ($((best_size / 1073741824)) GiB). Ese disco SE BORRA."
sleep 5
printf '%s\n' "${ans//$marker/$best}"
