# shellcheck shell=bash
# =============================================================================
#  lib/cluster.sh — Menú Mi PC: unir nodos al cluster
#  Lo carga pve-bootstrap.sh; no se ejecuta solo.
# =============================================================================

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
    printf '  %s Tu agente SSH (SSH agent) no tiene claves (ssh-add -l). El nodo usa tu clave para entrar en el principal:\n' "$KO"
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
  local pf
  printf '\n  %s%s%s → %s\n' "$B" "$SRV_ID" "$N" "$PRINCIPAL_ID"
  pf=$(env_file "$CLUSTER")
  [ -f "$pf" ] || { printf '  %s No existe %s\n' "$KO" "$pf"; return 1; }
  # Datos de esta unión: el nodo (cargado) y su principal
  J_NIP="$PVE_IP"; J_NNODE="$NODE_NAME"
  J_PIP=$(load_env "$pf" nokey; echo "$PVE_IP"); J_PNODE=$(load_env "$pf" nokey; echo "$NODE_NAME")

  join_check
  case $? in
    0) ;;
    3) : > "$SRV_DATA/EN-CLUSTER"; return 0 ;;   # ya estaba dentro
    *) return 1 ;;
  esac
  join_cluster_exists || return 1
  join_add || return 1
  join_storage
  : > "$SRV_DATA/EN-CLUSTER"
  printf '  %s Listo. Desde ahora %s se gestiona con iac/terraform/%s (node_name = "%s")\n' "$OK" "$J_NNODE" "$PRINCIPAL_ID" "$J_NNODE"
}

# ¿Se puede unir? Los dos responden, el nodo no está en otro cluster y está vacío.
# Devuelve 0 si se puede, 3 si ya está en este cluster y 1 si no se puede.
join_check() {
  local out
  if ! ssh $SSH_OPTS "root@$J_PIP" true 2>/dev/null; then
    printf '  %s No puedo entrar en el principal (root@%s). ¿Está encendido? Prueba antes Traer datos.\n' "$KO" "$J_PIP"; return 1
  fi
  if ! ssh $SSH_OPTS "root@$J_NIP" true 2>/dev/null; then
    printf '  %s No puedo entrar en el nodo (root@%s). ¿Está instalado? Prueba antes Traer datos.\n' "$KO" "$J_NIP"; return 1
  fi
  printf '  %s Conexión con %s y %s\n' "$OK" "$J_PIP" "$J_NIP"
  if cluster_has_node; then
    printf '  %s %s ya está en el cluster\n' "$OK" "$J_NNODE"; return 3
  fi
  if ssh $SSH_OPTS "root@$J_NIP" "test -f /etc/pve/corosync.conf"; then
    printf '  %s %s ya está en OTRO cluster. Para cambiarlo hay que reinstalarlo.\n' "$KO" "$J_NNODE"; return 1
  fi
  out=$(ssh $SSH_OPTS "root@$J_NIP" "qm list 2>/dev/null | tail -n +2; pct list 2>/dev/null | tail -n +2")
  if [ -n "$out" ]; then
    printf '  %s El nodo tiene VMs o contenedores; bórralos o muévelos antes:\n%s\n' "$KO" "$(printf '%s' "$out" | sed 's/^/    /')"
    return 1
  fi
}

# ¿El principal ya ve al nodo en su cluster?
cluster_has_node() {
  ssh $SSH_OPTS "root@$J_PIP" "pvecm nodes 2>/dev/null" | awk '{print $3}' | grep -qx "$J_NNODE"
}

# Si el principal aún no tiene cluster, lo crea (con el nombre del nodo, máx. 15 caracteres)
join_cluster_exists() {
  local cname; cname=$(printf '%s' "$J_PNODE" | cut -c1-15)
  ssh $SSH_OPTS "root@$J_PIP" "test -f /etc/pve/corosync.conf" && return 0
  printf '  %sCreando el cluster «%s» en %s...%s\n' "$D" "$cname" "$J_PNODE" "$N"
  ssh $SSH_OPTS "root@$J_PIP" "pvecm create '$cname'" >/dev/null 2>&1 \
    || { printf '  %s No pude crear el cluster (mira: ssh root@%s pvecm status)\n' "$KO" "$J_PIP"; return 1; }
  printf '  %s Cluster «%s» creado en %s\n' "$OK" "$cname" "$J_PNODE"
}

# Une el nodo: entra en el principal por SSH con tu clave (ssh -A) y espera a verlo dentro
join_add() {
  local out i=0
  printf '  %sUniendo %s (si tu agente SSH pide confirmación, apruébala)...%s\n' "$D" "$J_NNODE" "$N"
  ssh -A $SSH_OPTS "root@$J_NIP" "ssh $SSH_OPTS root@$J_PIP true" >/dev/null 2>&1 \
    || { printf '  %s El nodo no puede entrar en el principal con tu clave (¿reenvío del agente bloqueado? agent forwarding)\n' "$KO"; return 1; }
  if ! out=$(ssh -A $SSH_OPTS "root@$J_NIP" "pvecm add $J_PIP --use_ssh 1" 2>&1); then
    printf '  %s pvecm add falló:\n%s\n' "$KO" "$(printf '%s' "$out" | tail -n 15 | sed 's/^/    /')"; return 1
  fi
  while [ "$i" -lt 24 ]; do
    cluster_has_node && break
    sleep 5; i=$((i + 1))
  done
  [ "$i" -lt 24 ] || { printf '  %s %s no aparece en el cluster tras 2 min (mira: ssh root@%s pvecm status)\n' "$KO" "$J_NNODE" "$J_PIP"; return 1; }
  printf '  %s %s está en el cluster de %s\n' "$OK" "$J_NNODE" "$J_PNODE"
}

# Almacenamiento: la configuración del cluster es una sola. Los datosN del principal pasan a
# ser solo suyos, y los discos extra del nodo se añaden como datosN-<nodo>
join_storage() {
  local out
  out=$(ssh $SSH_OPTS "root@$J_NIP" "PNODE='$J_PNODE' NNODE='$J_NNODE' bash -s" <<'REMOTO' 2>&1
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
  printf '%s\n' "$out" | sed -n 's/^OK \(.*\)/  '"$OK"' Almacenamiento (storage): \1/p'
  printf '%s\n' "$out" | grep -v '^OK ' | grep -q . && printf '  %s Revisa los almacenamientos (storage):\n%s\n' "$WARN" "$(printf '%s' "$out" | grep -v '^OK ' | sed 's/^/    /')"
  return 0
}
