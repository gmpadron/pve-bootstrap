# shellcheck shell=bash
# =============================================================================
#  lib/servidores.sh — Menú Servidores: estado, añadir, editar, generar y elegir ISOs
#  Lo carga pve-bootstrap.sh; no se ejecuta solo.
# =============================================================================

show_status() {
  printf '  %sServidores%s\n' "$B" "$N"
  local info num tipo cl node ip pfx ngx dg id adm sp t st all
  info=$(all_info)
  if [ -z "$info" ]; then
    printf '  %s Aún no hay ninguno: empieza por %sServidores → Añadir servidor%s\n' "$WARN" "$B" "$N"
  else
    while IFS='|' read -r num tipo cl node ip pfx ngx dg id adm; do
      [ -n "$num" ] || continue
      sp="$SECRETS_DIR/data/$id"; all=1
      t="indep."; [ "$tipo" = nodo ] && t="nodo de $cl"
      if [ -f "$SECRETS_DIR/isos/$id.iso" ]; then st="ISO $OK"; else st="ISO ${D}–${N}"; all=0; fi
      if [ -f "$sp/INSTALACION-DATOS.md" ]; then st="$st · datos $OK"; else st="$st · datos ${D}–${N}"; all=0; fi
      if [ "$tipo" = nodo ]; then
        if [ -f "$sp/EN-CLUSTER" ]; then st="$st · cluster $OK"; else st="$st · cluster ${D}–${N}"; all=0; fi
      fi
      if [ "$all" = 1 ]; then printf '  %s ' "$OK"; else printf '  %s ' "$WARN"; fi
      # En una terminal angosta (TERM_COLS, de header) el estado va en su propio renglón
      if [ "${TERM_COLS:-80}" -lt 64 ]; then printf '%s %s %s\n      %s\n' "$(pad "$id" 10)" "$(pad "$ip" 15)" "$t" "$st"
      else printf '%s %s %s  %s\n' "$(pad "$id" 10)" "$(pad "$ip" 15)" "$(pad "$t" 10)" "$st"; fi
    done <<EOF
$info
EOF
  fi
  warn_bad_envs
  local c=0; [ -f "$SECRETS_DIR/certs/fullchain.pem" ] && [ -f "$SECRETS_DIR/certs/privkey.pem" ] && c=1
  mark "Certificados en infra/secrets/certs" "$c" "opcional: sin ellos, autofirmado temporal"
  echo
}

# Guarda el .env del servidor cargado, genera infra/ y comprueba que no choque con los demás
save_server() {
  CUR_SECTION=""; header
  printf '  %sGuardando %s%s\n\n' "$B" "$SRV_ID" "$N"
  derive
  save_env "$CFG_FILE"; printf '  %s %s\n' "$OK" "$CFG_FILE"
  generate_server
  echo
  if ! check_envs; then
    printf '\n  %s Corrige los .env (o usa %sServidores → Editar un servidor%s) y crea la ISO después.\n' "$KO" "$B" "$N"
    return 1
  fi
}

# Añadir servidor: tipo, modo, preguntas, siguiente .env libre y su ISO
do_add() {
  local num info m="${1:-}" n t node id
  num=$(next_num) || { CUR_SECTION=""; header; printf '  %s Ya hay 99 servidores (01-99)\n' "$KO"; pause; return; }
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
    NODE_NAME="pve$num"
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
  warn_bad_envs
  for f in "$@"; do
    load_env "$f"
    printf '  %s%s%s  %s(%s)%s\n' "$B" "$SRV_ID" "$N" "$D" "$(basename "$f")" "$N"
    validate_all || bad=1
    echo
  done
  [ "$bad" = 0 ] || { printf '  %s Corrige los errores de arriba y vuelve a intentarlo.\n' "$KO"; return 1; }
  check_envs || { printf '\n  %s Corrige los .env y vuelve a intentarlo.\n' "$KO"; return 1; }
  for f in "$@"; do load_env "$f"; validate_all >/dev/null; generate_server; done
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
  local opts=() pend=()
  for f in "${files[@]}"; do
    load_env "$f" nokey
    if [ -f "$SRV_ISO" ]; then opts+=("$SRV_ID|ya tiene ISO: la rehago")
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
