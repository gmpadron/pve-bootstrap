# shellcheck shell=bash
# =============================================================================
#  lib/iso.sh — Crear las ISOs: herramienta, descarga de la oficial, certificados y build
#  Lo carga pve-bootstrap.sh; no se ejecuta solo.
# =============================================================================

ISO_BASES="${PVE_BOOTSTRAP_ISO_BASES:-https://enterprise.proxmox.com/iso https://download.proxmox.com/iso}"

# El script que crea la ISO está en lib/iso-build.sh: se ejecuta tal cual en tu equipo
# o dentro del contenedor Debian
ISO_BUILD_SCRIPT=$(cat "$SCRIPT_DIR/lib/iso-build.sh" 2>/dev/null) \
  || die "No encuentro $SCRIPT_DIR/lib/iso-build.sh (clona el repo completo)."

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

# Última ISO oficial de Proxmox, descargada y verificada en secrets/isos → ISO_SRC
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
  local isopath="$SECRETS_DIR/isos/$iso" sums want got
  mkdir -p "$SECRETS_DIR/isos"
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

# Certificados del servidor cargado: secrets/certs/NN-nombre/ si existe, si no secrets/certs/.
# → CERT_DIR y CERTS (1 = los meto en la ISO). Devuelve 1 si eliges Volver.
iso_certs() {
  CERTS=0
  [ "$TIPO" = nodo ] && return 0     # un nodo no tiene nginx
  while :; do
    CERT_DIR="$SECRETS_DIR/certs"
    [ -f "$SECRETS_DIR/certs/$SRV_ID/fullchain.pem" ] && CERT_DIR="$SECRETS_DIR/certs/$SRV_ID"
    if [ -f "$CERT_DIR/fullchain.pem" ] && [ -f "$CERT_DIR/privkey.pem" ]; then
      if grep -q "BEGIN CERTIFICATE" "$CERT_DIR/fullchain.pem" && grep -q "PRIVATE KEY" "$CERT_DIR/privkey.pem"; then
        printf '  %s Certificados en infra/%s\n' "$OK" "${CERT_DIR#"$INFRA_DIR"/}"; CERTS=1; return 0
      fi
      printf '  %s Los archivos de infra/%s no parecen certificados PEM\n' "$KO" "${CERT_DIR#"$INFRA_DIR"/}"
    else
      printf '  %s No hay certificados en infra/secrets/certs/ (ni en infra/secrets/certs/%s/)\n' "$WARN" "$SRV_ID"
    fi
    menu "¿Qué hago?" "Ya los copié|volver a comprobar" \
      "Seguir sin certificados|nginx con uno autofirmado temporal" "Volver|al menú"
    case "$MENU_RESULT" in 0) continue ;; 1) return 0 ;; *) return 1 ;; esac
  done
}

# Crea la ISO del servidor cargado con la ISO oficial ISO_SRC y la contraseña ROOTPW.
# → ISO_OUT. Devuelve 1 si falla.
iso_build() {
  local build="$SECRETS_DIR/isos/build"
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
    ( export WORK="$SECRETS_DIR/isos" SRC_ISO="$ISO_SRC" DISK_MODE="$disk_mode"; bash -c "$ISO_BUILD_SCRIPT" ) || rc=$?
  else
    local mnt="$SECRETS_DIR/isos"
    [ "$OS_KIND" = win ] && mnt=$(to_win "$SECRETS_DIR/isos")
    MSYS_NO_PATHCONV=1 docker run --rm --platform linux/amd64 \
      -e WORK=/work -e SRC_ISO="$ISO_SRC" -e DISK_MODE="$disk_mode" -v "$mnt:/work" debian:trixie \
      bash -c "$ISO_BUILD_SCRIPT" || rc=$?
  fi
  rm -f "$build/rootpw.txt"

  local out; out=$(ls -t "$SECRETS_DIR"/isos/*-auto-from-iso.iso 2>/dev/null | head -1)
  if [ "$rc" != 0 ] || [ -z "$out" ]; then
    printf '  %s No se pudo crear la ISO de %s (código %s). Revisa los mensajes de arriba.\n' "$KO" "$SRV_ID" "$rc"
    rm -rf "$build"; rm -f "$SECRETS_DIR"/isos/*-auto-from-iso.iso; return 1
  fi
  # Una ISO por servidor (secrets/isos/NN-nombre.iso): la nueva sustituye a la anterior
  ISO_OUT="$SRV_ISO"
  rm -f "$ISO_OUT"; mv "$out" "$ISO_OUT"
  rm -rf "$build"   # contenía el hash de root y la clave del certificado
}

# Crea la ISO de cada .env dado (ya validados y generados)
make_isos() {
  local f n=$# done_list="" fail=0
  CUR_SECTION=""; header
  if [ "$n" = 1 ]; then printf '  %sCrear la ISO%s\n\n' "$B" "$N"; else printf '  %sCrear %s ISOs%s\n\n' "$B" "$n" "$N"; fi
  isos_data_ok "$@" || { pause; return; }
  iso_builder || { pause; return; }
  echo
  ask_rootpw "$n"
  # ISO oficial: una vez para todas
  echo
  iso_download || { ROOTPW=""; pause; return; }

  for f in "$@"; do
    load_env "$f"; derive
    printf '\n  %s%s%s  %s(%s)%s\n' "$B" "$SRV_ID" "$N" "$D" "$TIPO_TXT" "$N"
    iso_certs || { ROOTPW=""; return; }
    [ "$PWMODE" = gen ] && ROOTPW=$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 20)
    if iso_build; then
      [ "$PWMODE" = gen ] && save_rootpw
      done_list="$done_list$SRV_ID|$ISO_OUT|$DISK_TXT|$CERTS|$TIPO"$'\n'
      printf '  %s ISO de %s lista\n' "$OK" "$SRV_ID"
    else
      fail=1
    fi
  done
  ROOTPW=""
  isos_summary "$n" "$fail" "$done_list"
  pause
}

# ¿Tienen todos los .env los datos imprescindibles para instalar?
isos_data_ok() {
  local f v miss bad=0
  for f in "$@"; do
    load_env "$f"; miss=""
    for v in DISK DOMAIN ADMIN_EMAIL SSH_PUB_KEY; do { [ "${!v}" = PENDIENTE ] || [ -z "${!v}" ]; } && miss="$miss $v"; done
    [ -n "$miss" ] && { printf '  %s %s: faltan datos:%s\n' "$KO" "$SRV_ID" "$miss"; bad=1; }
  done
  [ "$bad" = 0 ] || { printf '    %sRellénalos (Servidores → Editar un servidor) y vuelve a intentarlo.%s\n' "$D" "$N"; return 1; }
  printf '  %s Configuración completa\n' "$OK"
}

# Contraseña de root → PWMODE (gen = una aleatoria por servidor · own = la escribes tú) y ROOTPW
ask_rootpw() {
  local rp2
  if [ "$1" = 1 ]; then
    menu "Contraseña de root de Proxmox" "Generarla|aleatoria; la guardo en infra/secrets/data/NN-nombre/" \
      "Escribirla yo|no se guarda en ningún sitio"
  else
    menu "Contraseña de root de Proxmox" "Generar una para cada uno|aleatorias; en infra/secrets/data/NN-nombre/" \
      "Escribirla yo|la misma para todos; no se guarda"
  fi
  ROOTPW=""; PWMODE=gen
  [ "$MENU_RESULT" = 1 ] || return 0
  PWMODE=own
  while :; do
    printf '%s?%s Contraseña de root (mín. 8): ' "$G" "$N"; IFS= read -rs ROOTPW; echo
    printf '%s?%s Repítela: ' "$G" "$N"; IFS= read -rs rp2; echo
    [ "$ROOTPW" = "$rp2" ] && [ ${#ROOTPW} -ge 8 ] && return 0
    printf '  %s No coinciden o tiene menos de 8 caracteres\n' "$KO"
  done
}

save_rootpw() {
  ( umask 077; mkdir -p "$SRV_DATA"
    printf 'Contraseña de root de Proxmox de %s (%s): %s\nPásala a tu gestor de contraseñas y borra este archivo.\n' \
      "$SRV_ID" "$(date '+%Y-%m-%d')" "$ROOTPW" > "$SRV_DATA/ROOT-PASSWORD.txt" )
}

# Resumen final: ISOs creadas, avisos y siguientes pasos
isos_summary() {
  local n="$1" fail="$2" done_list="$3" id iso dtxt c t anycert=0 anynode=0
  printf '\n%s%s%s\n' "$BR" "$LINE" "$N"
  if [ -n "$done_list" ]; then
    if [ "$n" = 1 ]; then printf '%s%sISO lista.%s\n\n' "$G" "$B" "$N"; else printf '%s%sISOs listas.%s\n\n' "$G" "$B" "$N"; fi
    while IFS='|' read -r id iso dtxt c t; do
      [ -n "$id" ] || continue
      printf '  %s%s%s\n  %s%s%s\n' "$B" "$id" "$N" "$D" "${iso#"$(pwd)"/}" "$N"
      printf '    %s¡Borra el disco: %s!%s\n' "$Y" "$dtxt" "$N"
      [ "$c" = 1 ] && anycert=1; [ "$t" = nodo ] && anynode=1
    done <<EOF
$done_list
EOF
    echo
    [ "$PWMODE" = gen ] && printf '  %s Contraseña de root en infra/secrets/data/NN-nombre/ROOT-PASSWORD.txt\n' "$WARN"
    [ "$anycert" = 1 ] && printf '  %s Las ISOs con certificados llevan tu clave privada: guarda el USB como una contraseña\n' "$WARN"
    printf '\n  %sSiguientes pasos%s\n' "$B" "$N"
    printf '  1. Graba cada ISO en un USB con balenaEtcher\n'
    printf '  2. Arranca cada servidor desde su USB → %sAutomated Installation%s\n' "$B" "$N"
    printf '  3. Espera 20-30 min y elige %sMi PC → Traer datos%s\n' "$B" "$N"
    [ "$anynode" = 1 ] && printf '  4. Con los nodos instalados: %sMi PC → Unir nodos al cluster%s\n' "$B" "$N"
  fi
  [ "$fail" = 1 ] && printf '\n  %s Alguna ISO no se pudo crear: mira los mensajes de arriba\n' "$KO"
  return 0
}
