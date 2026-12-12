#!/usr/bin/env bash
# =============================================================================
#  Prueba rápida de pve-bootstrap.sh, sin servidor ni Docker de verdad.
#    1. Genera infra/ e iac/ con 3 servidores (2 independientes y 1 nodo)
#    2. Rechaza dos .env con la misma IP
#    3. Crea la ISO (con un Docker y una descarga falsos que comprueban lo que reciben)
#  Uso: bash tests/smoke.sh
# =============================================================================
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
FAILS=0
ok()   { printf '  ✓ %s\n' "$1"; }
fail() { printf '  ✗ %s\n' "$1"; FAILS=1; }
check() { local msg="$1"; shift; if "$@"; then ok "$msg"; else fail "$msg"; fi; }

# --- Entorno aislado: HOME propio y programas falsos ---------------------------
mkdir -p "$W/home" "$W/bin" "$W/p"
export HOME="$W/home" PATH="$W/bin:$PATH" NO_COLOR=1

# curl falso: índice de ISOs, SHA256SUMS y la ISO oficial
cat > "$W/bin/curl" <<'EOF'
#!/usr/bin/env bash
out=""; url=""; prev=""
for a in "$@"; do [ "$prev" = -o ] && out="$a"; case "$a" in http*) url="$a" ;; esac; prev="$a"; done
iso="contenido-iso"
case "$url" in
  */SHA256SUMS)   printf '%s  proxmox-ve_9.1-1.iso\n' "$(printf '%s\n' "$iso" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)" ;;
  */proxmox-ve_*) printf '%s\n' "$iso" > "$out" ;;
  */)             echo '<a href="proxmox-ve_9.1-1.iso">'; ;;
  *)              exit 22 ;;
esac
EOF
# docker falso: comprueba lo que recibiría el contenedor y deja una ISO
cat > "$W/bin/docker" <<'EOF'
#!/usr/bin/env bash
[ "$1" = info ] && exit 0
[ "$1" = run ] || exit 1
for a in "$@"; do case "$a" in *:/work) w="${a%:/work}" ;; SRC_ISO=*) src="${a#SRC_ISO=}" ;; esac; done
[ -f "$w/$src" ] || { echo "docker falso: falta la ISO oficial"; exit 1; }
for f in answer.toml first-boot.sh rootpw.txt; do
  [ -f "$w/build/$f" ] || { echo "docker falso: falta build/$f"; exit 1; }
done
bash -n "$w/build/first-boot.sh" || { echo "docker falso: first-boot.sh con errores"; exit 1; }
echo ISO > "$w/proxmox-ve_9.1-1-auto-from-iso.iso"
EOF
chmod +x "$W/bin/"*

# --- Configuración: 01 independiente, 02 nodo de 01, 03 independiente --------
KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPruebaPruebaPruebaPruebaPruebaPruebaPrue prueba"
cd "$W/p" || exit 1
sed -e "s|^DISK=.*|DISK='max'|" -e "s|^DOMAIN=.*|DOMAIN='example.com'|" \
    -e "s|^ADMIN_EMAIL=.*|ADMIN_EMAIL='admin@example.com'|" -e "s|^SSH_PUB_KEY=.*|SSH_PUB_KEY='$KEY'|" \
    "$REPO/pve-bootstrap.env.example" > pve-bootstrap.env
cat > pve-bootstrap-02.env <<EOF
TIPO='nodo'
CLUSTER='01'
PVE_IP='192.168.1.203'
NODE_NAME='pve02'
DISK='max'
DOMAIN='example.com'
ADMIN_EMAIL='admin@example.com'
SSH_PUB_KEY='$KEY'
EOF
sed -e "s|^PVE_IP=.*|PVE_IP='192.168.1.210'|" -e "s|^NGINX_IP=.*|NGINX_IP='192.168.1.211'|" \
    -e "s|^DEFGUARD_IP=.*|DEFGUARD_IP='192.168.1.212'|" -e "s|^NODE_NAME=.*|NODE_NAME='pve03'|" \
    pve-bootstrap.env > pve-bootstrap-03.env
S="$REPO/pve-bootstrap.sh"

echo "1. Generar con 3 servidores"
bash "$S" --solo-config >"$W/gen.log" 2>&1; rc=$?
check "--solo-config termina bien" test "$rc" = 0
check "01 independiente: con nginx y Defguard" test -f infra/bootstrap/01-pve01/nginx-defguard.conf
check "02 nodo: sin nginx ni carpeta de Terraform propia" \
  bash -c '[ ! -e infra/bootstrap/02-pve02/nginx-defguard.conf ] && [ ! -e iac/terraform/02-pve02 ]'
check "el nodo está en el Terraform de su principal" \
  grep -q 'nodes *= \["pve01", "pve02"\]' iac/terraform/01-pve01/pve-bootstrap.auto.tfvars
check "first-boot.sh generados sin errores de sintaxis" \
  bash -c 'for f in infra/bootstrap/*/first-boot.sh; do bash -n "$f" || exit 1; done'
# Solo pueden quedar los que se rellenan al crear la ISO (ROOT_HASH, EMBED) o en el servidor (ADMIN_PW, DB_PW)
check "sin marcadores @@...@@ sin rellenar" \
  bash -c '! grep -rhoE "@@[A-Z_]+@@" infra/bootstrap iac | grep -vxE "@@(ROOT_HASH|EMBED|ADMIN_PW|DB_PW)@@" | grep -q .'

echo "2. Rechazar .env que chocan"
cp pve-bootstrap-03.env "$W/03.env"
sed "s|^PVE_IP=.*|PVE_IP='192.168.1.203'|" "$W/03.env" > pve-bootstrap-03.env
bash "$S" --solo-config >"$W/dup.log" 2>&1; rc=$?
check "IP repetida → falla y lo dice" bash -c "[ $rc != 0 ] && grep -q 'IP repetida' '$W/dup.log'"
cp "$W/03.env" pve-bootstrap-03.env

echo "3. Crear la ISO"
mkdir -p infra/secrets/certs
printf -- '-----BEGIN CERTIFICATE-----\nX\n-----END CERTIFICATE-----\n' > infra/secrets/certs/fullchain.pem
printf -- '-----BEGIN PRIVATE KEY-----\nX\n-----END PRIVATE KEY-----\n' > infra/secrets/certs/privkey.pem
# Respuestas: 1 = generar la contraseña de root · Enter = volver al menú
printf '1\n\n' | bash "$S" --config pve-bootstrap.env >"$W/iso.log" 2>&1
check "ISO creada en infra/secrets/isos/01-pve01.iso" test -s infra/secrets/isos/01-pve01.iso
check "contraseña de root guardada" test -s infra/secrets/data/01-pve01/ROOT-PASSWORD.txt
check "no quedan restos del build (hash de root, clave del certificado)" test ! -e infra/secrets/isos/build
[ "$FAILS" = 0 ] || { echo; echo "--- Salida de la ISO ---"; cat "$W/iso.log"; }

echo
if [ "$FAILS" = 0 ]; then echo "Todo correcto"; else echo "HAY FALLOS"; exit 1; fi
