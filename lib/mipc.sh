# shellcheck shell=bash
# =============================================================================
#  lib/mipc.sh — Menú Mi PC: Preparar mi PC (Terraform, Ansible, SSH) y Traer datos
#  Lo carga pve-bootstrap.sh; no se ejecuta solo.
# =============================================================================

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

# Bloque de ~/.ssh/config con todos los servidores. El 01 conserva los nombres cortos
# de siempre (ssh pve, ssh nginx, ssh defguard)
ssh_block() {
  local key="${SSH_PUB_PATH%.pub}" idl="" num tipo cl node ip pfx ngx dg id adm a
  [ -n "$SSH_PUB_PATH" ] && [ -f "$(expand_path "$key")" ] && idl="  IdentityFile $key"
  printf '%s\n' "# >>> pve-bootstrap >>>"
  all_info | while IFS='|' read -r num tipo cl node ip pfx ngx dg id adm; do
    [ -n "$num" ] || continue
    a=""; [ "$num" = 01 ] && a=" pve"
    printf 'Host %s%s\n  HostName %s\n  User root\n' "$node" "$a" "$ip"; [ -n "$idl" ] && printf '%s\n' "$idl"
    [ "$tipo" = nodo ] && continue
    a=""; [ "$num" = 01 ] && a=" nginx"
    printf 'Host nginx-%s%s\n  HostName %s\n  User root\n' "$node" "$a" "$ngx"; [ -n "$idl" ] && printf '%s\n' "$idl"
    a=""; [ "$num" = 01 ] && a=" defguard"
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
      if [ -f "$SRV_DATA/EN-CLUSTER" ]; then st="ya está en el cluster de $(env_id "$CLUSTER")"
      else st="se une al cluster de $(env_id "$CLUSTER")"; pend+=("$f"); fi
    else
      if [ -f "$SRV_DATA/INSTALACION-DATOS.md" ]; then st="datos traídos: los vuelvo a pedir"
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
  mkdir -p "$SRV_DATA"; chmod 700 "$SECRETS_DIR" "$SECRETS_DIR/data" "$SRV_DATA" 2>/dev/null
  local dest="$SRV_DATA/INSTALACION-DATOS.md"
  printf '  %sConectando con root@%s...%s\n' "$D" "$PVE_IP" "$N"
  fetch_wait "$dest"
  case $? in
    0) fetch_done "$dest"; return 0 ;;
    1) return 1 ;;     # cancelado: no sigo con los demás servidores
    *) return 0 ;;     # no se pudo, ya está explicado: sigo con el siguiente
  esac
}

# Intenta copiar el archivo hasta que se pueda. Espera en vez de fallar mientras la red no
# responde (o macOS pide el permiso de «Red local») o el servidor sigue con el primer arranque.
# Devuelve 0 si lo copió, 1 si lo cancelas y 2 si no tiene sentido seguir esperando.
fetch_wait() {
  local dest="$1" rel="${1#"$INFRA_DIR"/}" err fb msg every waited=0 limit=2700 hint=""
  [ "$OS_KIND" = mac ] && hint=" Si macOS pregunta por la «Red local», pulsa Permitir."
  while :; do
    err=$(scp -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes \
          "root@$PVE_IP:/root/INSTALACION-DATOS.md" "$dest" 2>&1) && { printf '\r\033[2K'; return 0; }
    if printf '%s' "$err" | grep -q "IDENTIFICATION HAS CHANGED"; then
      printf '\r\033[2K  %s La huella SSH (host key) de %s cambió (normal tras reinstalar)\n' "$WARN" "$PVE_IP"
      menu "¿Borro la huella vieja y reintento?" "Sí|ssh-keygen -R $PVE_IP" "No|volver"
      [ "$MENU_RESULT" = 0 ] || return 1
      ssh-keygen -R "$PVE_IP" >/dev/null 2>&1; continue
    fi
    if printf '%s' "$err" | grep -qi "no such file"; then
      fb=$(first_boot_state)
      if [ "$fb" = FIN ]; then
        printf '\r\033[2K  %s El primer arranque (first boot) ya terminó, pero el servidor ya no tiene el archivo.\n' "$WARN"
        if [ -f "$dest" ]; then
          printf '    %sLo trajiste antes y se borró de allí. Tu copia sigue en %sinfra/%s%s\n' "$D" "$B" "$rel" "$N"
          printf '    %s(Solo hay datos nuevos si reinstalas el servidor.)%s\n' "$D" "$N"
        else
          printf '    %sSi guardaste las contraseñas y el token en tu gestor de contraseñas, no hace falta nada.%s\n' "$D" "$N"
          printf '    %sSi no: cambia las contraseñas en el servidor (passwd) y crea otro token, o reinstálalo.%s\n' "$D" "$N"
        fi
        return 2
      fi
      every=30
      case "$fb" in
        NOLOG) msg="El primer arranque (first boot) aún no ha empezado; espero..." ;;
        "")    msg="El servidor aún está con el primer arranque (first boot); espero a que termine..." ;;
        *)     msg="First boot: $fb" ;;
      esac
    elif printf '%s' "$err" | grep -Eqi "no route to host|network is unreachable|host is down|timed out|connection refused|connection reset|connection closed"; then
      every=5; msg="Esperando a que el servidor responda...$hint"
    else
      printf '\r\033[2K  %s No pude conectar:\n%s\n' "$KO" "$(printf '%s' "$err" | sed 's/^/    /')"
      printf '%s' "$err" | grep -qi "permission denied" && \
        printf '    %s¿Está tu clave SSH cargada? (ssh-add -l)%s\n' "$D" "$N"
      return 2
    fi
    if [ "$waited" -ge "$limit" ]; then
      printf '\r\033[2K  %s Sigo sin poder traer los datos tras %s min.\n' "$KO" "$((limit / 60))"
      printf '    %sMira el progreso: ssh root@%s tail -f /var/log/pve-bootstrap.log%s\n' "$D" "$PVE_IP" "$N"
      return 2
    fi
    wait_line "$msg" "$waited"
    sleep "$every"; waited=$((waited + every))
  done
}

# En qué va el primer arranque del servidor: FIN, NOLOG (no ha empezado) o el paso actual
first_boot_state() {
  ssh -o ConnectTimeout=10 -o BatchMode=yes "root@$PVE_IP" \
    'L=/var/log/pve-bootstrap.log; [ -f $L ] || { echo NOLOG; exit; }
     if tail -n 1 $L | grep -q "^Terminado"; then echo FIN; else grep "^==> " $L | tail -n 1 | cut -c14-; fi' 2>/dev/null
}

# Línea de espera que se reescribe en su sitio. Si no cabe se recorta: si saltara de línea,
# \r ya no la borraría y se repetiría.
wait_line() {
  local msg="$1" tail_txt=" ($(($2 / 60)) min · Ctrl+C para cancelar)" room
  term_size; room=$((TERM_COLS - 5 - ${#tail_txt}))
  [ "$room" -lt 10 ] && { tail_txt=""; room=$((TERM_COLS - 5)); }
  [ "${#msg}" -gt "$room" ] && msg="${msg:0:$((room - 1))}…"
  printf '\r\033[2K  %s %s%s%s%s' "$WARN" "$msg" "$D" "$tail_txt" "$N"
}

# Ya copiado: guarda el token, dice cómo fue el primer arranque y ofrece borrar la copia del servidor
fetch_done() {
  local dest="$1" tok
  chmod 600 "$dest"
  printf '  %s Copiado a tu ordenador: %sinfra/%s%s\n' "$OK" "$B" "${dest#"$INFRA_DIR"/}" "$N"
  # Un nodo recién instalado aún no está en el cluster
  rm -f "$SRV_DATA/EN-CLUSTER"
  if [ "$TIPO" = nodo ]; then
    printf '  %s Es un nodo: el token de Terraform es el de %s\n' "$OK" "$PRINCIPAL_ID"
  else
    tok=$(sed -n 's/.*\(terraform@pve!tf=[A-Za-z0-9-]*\).*/\1/p' "$dest" | head -1)
    if [ -n "$tok" ]; then
      ( umask 077; printf '%s' "$tok" > "$SRV_DATA/proxmox_token" )
      printf '  %s Token de Terraform en %sinfra/secrets/data/%s/proxmox_token%s\n' "$OK" "$B" "$SRV_ID" "$N"
    else
      printf '  %s El archivo no trae token (mira la tabla de estado)\n' "$WARN"
    fi
  fi
  grep -q "Estado: Todo correcto" "$dest" && printf '  %s El primer arranque (first boot) terminó sin fallos\n' "$OK" \
    || printf '  %s El primer arranque (first boot) tuvo fallos: abre el archivo y mira la tabla\n' "$WARN"
  echo
  printf '  Ya tienes los datos en tu ordenador. En el servidor sigue quedando una copia\n'
  printf '  en %s/root/INSTALACION-DATOS.md%s, con todas las contraseñas en texto plano.\n\n' "$B" "$N"
  menu "¿Borro la copia del servidor?" "Sí, bórrala (Recommended)|ya tengo la mía en infra/secrets/data/$SRV_ID" "No|la dejo en el servidor"
  if [ "$MENU_RESULT" = 0 ]; then
    ssh -o ConnectTimeout=10 "root@$PVE_IP" 'shred -u /root/INSTALACION-DATOS.md 2>/dev/null || rm -f /root/INSTALACION-DATOS.md' \
      && printf '  %s Borrada del servidor. Tu copia sigue en infra/secrets/data/%s/\n' "$OK" "$SRV_ID"
  fi
  printf '\n  Ábrelo con: %scat %s%s\n' "$B" "$dest" "$N"
  printf '  %sPasa las contraseñas a tu gestor; el paso a paso de lo que falta está dentro.%s\n' "$D" "$N"
  [ "$TIPO" = nodo ] && printf '  %sSiguiente: Mi PC → Unir nodos al cluster%s\n' "$D" "$N"
  return 0
}
