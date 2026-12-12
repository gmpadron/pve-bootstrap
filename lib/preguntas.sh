# shellcheck shell=bash
# =============================================================================
#  lib/preguntas.sh — Preguntas: secciones del modo guiado, clave SSH y resumen
#  Lo carga pve-bootstrap.sh; no se ejecuta solo.
# =============================================================================

# Un nodo no tiene nginx, Defguard ni VPN propios: solo red, servidor, dominio y usuario
SEC_LIST="1 2 3 4 5 6"; SEC_POS=1
set_sections() {
  if [ "$TIPO" = nodo ]; then SEC_LIST="1 2 4 6"; CONFIG_SECTIONS="red servidor dominios usuario"
  else SEC_LIST="1 2 3 4 5 6"; CONFIG_SECTIONS="red servidor servicios dominios vpn usuario"; fi
}
secn() { echo "$SEC_POS/$(echo $SEC_LIST | wc -w | tr -d ' ')"; }
run_section() { case "$1" in
  1) sec_red ;; 2) sec_servidor ;; 3) sec_servicios ;; 4) sec_dominios ;; 5) sec_vpn ;; 6) sec_usuario ;;
esac; }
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
  printf '  %s Otros discos internos: all = borrarlos y añadirlos como almacenamiento (storage: datos1, datos2...)\n' "$WARN"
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

check_ssh_key() {
  # 1. Ya viene puesta (pve-bootstrap.env o pegada antes)
  if [ -n "$SSH_PUB_KEY" ] && [ "$SSH_PUB_KEY" != PENDIENTE ] && v_sshkey "$SSH_PUB_KEY"; then
    printf '  %s Clave SSH: %s%s…%s\n' "$OK" "$D" "$(printf '%s' "$SSH_PUB_KEY" | cut -c1-40)" "$N"; return
  fi
  local real; real=$(expand_path "$SSH_PUB_PATH")
  while [ ! -f "$real" ]; do
    # 2. Agente SSH (1Password, Bitwarden, llavero...)
    if agent_key; then
      printf '  %s Clave del agente SSH (SSH agent): %s%s…%s\n' "$OK" "$D" "$(printf '%s' "$SSH_PUB_KEY" | cut -c1-40)" "$N"; return
    fi
    printf '  %s No existe %s\n' "$WARN" "$SSH_PUB_PATH"
    local opts=("Pegar la clave pública|public key: ssh-ed25519 AAAA... (de tu gestor de contraseñas, por ejemplo)")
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
