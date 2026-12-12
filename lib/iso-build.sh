#!/usr/bin/env bash
# =============================================================================
#  iso-build.sh — crea la ISO automática. Lo ejecuta pve-bootstrap.sh, en tu equipo
#  (si tienes proxmox-auto-install-assistant) o dentro de un contenedor Debian.
#
#  Variables: WORK (carpeta con la ISO oficial y build/), SRC_ISO (nombre de la ISO
#  oficial) y DISK_MODE (si no está vacío, mete elegir-disco.sh en el instalador).
#  En build/: answer.toml, first-boot.sh, rootpw.txt y, con DISK_MODE, elegir-disco.sh.
# =============================================================================
set -e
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
fi
