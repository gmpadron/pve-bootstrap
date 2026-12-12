#!/bin/bash
# =============================================================================
#  first-boot.sh — se ejecuta UNA vez, solo, al terminar de instalar Proxmox.
#  Generado por pve-bootstrap.sh. Puedes leerlo o editarlo antes de crear la ISO.
#
#  Log:        /var/log/pve-bootstrap.log
#  Resultado:  /root/INSTALACION-DATOS.md  (contraseñas, token y estado)
# =============================================================================
set -u
export DEBIAN_FRONTEND=noninteractive
LOG=/var/log/pve-bootstrap.log
exec >>"$LOG" 2>&1
DATOS=/root/INSTALACION-DATOS.md
WORK=/root/pve-bootstrap
mkdir -p "$WORK" && chmod 700 "$WORK"

# --- Configuración -----------------------------------------------------------
SRV_ID='@@SRV_ID@@'
TIPO='@@TIPO@@'              # independiente = con Defguard y nginx · nodo = solo Proxmox
PRINCIPAL_ID='@@PRINCIPAL_ID@@'
NODE_NAME='@@NODE_NAME@@'
PVE_IP='@@PVE_IP@@'
PREFIX='@@PREFIX@@'
GATEWAY='@@GATEWAY@@'
DNS='@@DNS@@'
LAN_CIDR='@@LAN_CIDR@@'
NGINX_IP='@@NGINX_IP@@'
NGINX_VMID='@@NGINX_VMID@@'
DEFGUARD_IP='@@DEFGUARD_IP@@'
DEFGUARD_VMID='@@DEFGUARD_VMID@@'
DATASTORE='@@DATASTORE@@'
BRIDGE='@@BRIDGE@@'
ENROLL_DOMAIN='@@ENROLL_DOMAIN@@'
PANEL_DOMAIN='@@PANEL_DOMAIN@@'
VPN_DOMAIN='@@VPN_DOMAIN@@'
VPN_CIDR='@@VPN_CIDR@@'
WG_PORT='@@WG_PORT@@'
EXTRA_DISKS='@@EXTRA_DISKS@@'
ADMIN_USER='@@ADMIN_USER@@'
SSH_PUB_KEY='@@SSH_PUB_KEY@@'

# --- Archivos incrustados (pve-bootstrap.sh los añade aquí al crear la ISO) ---
EMBED_NGINX=''
EMBED_USERDATA=''
EMBED_FULLCHAIN=''
EMBED_PRIVKEY=''
# @@EMBED@@

# --- Utilidades --------------------------------------------------------------
ROWS=""
FAILED=0
ok()   { echo "[OK] $1";    ROWS="$ROWS| ✓ | $1 |"$'\n'; }
fail() { echo "[FALLO] $1"; ROWS="$ROWS| ✗ | $1 |"$'\n'; FAILED=1; }
step() { echo; echo "==> $(date '+%H:%M:%S') $1"; }
gen_pw() { tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$1"; }
unb64() { printf '%s' "$1" | base64 -d > "$2"; }
# Reintenta un comando (descargas, apt...) antes de darlo por fallido
retry() {
  local n=0
  until "$@"; do
    n=$((n + 1)); [ "$n" -ge 4 ] && return 1
    echo "  falló, reintento $n de 3 en 15 s..."; sleep 15
  done
}
# Arquitectura del servidor (amd64 casi siempre): las plantillas e imágenes deben coincidir
ARCH=$(dpkg --print-architecture 2>/dev/null || echo amd64)

ADMIN_PW=$(gen_pw 20)
CT_ROOT_PW=$(gen_pw 20)
DB_PW=$(gen_pw 32)
TOKEN="(no se pudo crear)"
CERT_MODE="tus certificados"
WORK_NOTE="- Puedes repetir este script: \`bash $WORK/first-boot.sh\`"

write_datos() {
  local estado="Todo correcto" accesos servicios falta logs
  [ "$FAILED" = 1 ] && estado="Hubo fallos: mira la tabla y el log"
  logs="- Log completo: \`/var/log/pve-bootstrap.log\`"
  [ "$TIPO" = nodo ] || logs="$logs
- Log de la VM: \`ssh $ADMIN_USER@$DEFGUARD_IP sudo cat /var/log/cloud-init-output.log\`"
  if [ "$TIPO" = nodo ]; then
    accesos="| Proxmox web https://$PVE_IP:8006 | root (Linux PAM) | la que elegiste al crear la ISO |
| Proxmox web | $ADMIN_USER (Linux PAM) | \`$ADMIN_PW\` (tras unirlo, la web usa los usuarios del cluster) |
| SSH al host | root o $ADMIN_USER | solo con tu clave SSH |

Token de Terraform: el de \`$PRINCIPAL_ID\` (este nodo se gestiona desde su Terraform)."
    servicios="| Proxmox (nodo) | https://$PVE_IP:8006 |
| Cluster | se une al de \`$PRINCIPAL_ID\` |"
    falta="1. **Unirlo al cluster** desde tu ordenador: \`bash pve-bootstrap.sh\` → **Mi PC → Unir nodos al cluster**.
   Antes no crees VMs ni contenedores aquí: un nodo tiene que estar vacío para unirse.
2. **Reinicia el host** cuando puedas, para cargar el kernel actualizado."
  else
    accesos="| Proxmox web https://$PVE_IP:8006 | root (Linux PAM) | la que elegiste al crear la ISO |
| Proxmox web | $ADMIN_USER (Linux PAM) | \`$ADMIN_PW\` |
| SSH al host | root o $ADMIN_USER | solo con tu clave SSH |
| CT $NGINX_VMID nginx (consola) | root | \`$CT_ROOT_PW\` |
| VM $DEFGUARD_VMID Defguard (consola) | $ADMIN_USER | \`$ADMIN_PW\` (SSH solo con clave) |
| PostgreSQL de Defguard | defguard | \`$DB_PW\` |

Token de Terraform: \`$TOKEN\`"
    servicios="| Proxmox | https://$PVE_IP:8006 |
| nginx (CT $NGINX_VMID) | $NGINX_IP — certificados: $CERT_MODE |
| Defguard (VM $DEFGUARD_VMID) | $DEFGUARD_IP |
| Panel de Defguard | https://$PANEL_DOMAIN (solo LAN/VPN) |
| Enrollment | https://$ENROLL_DOMAIN |
| VPN | $VPN_DOMAIN:$WG_PORT/udp — red $VPN_CIDR |"
    local vnet="${VPN_CIDR%/*}"
    local vpn_gw="${vnet%.*}.$(( ${vnet##*.} + 1 ))/${VPN_CIDR#*/}"
    falta="1. **Router:** TCP 80 y 443 → $NGINX_IP · UDP $WG_PORT → $DEFGUARD_IP
2. **DNS** (en Cloudflare):

   | Nombre | Apunta a | Nube |
   |---|---|---|
   | \`$ENROLL_DOMAIN\` | tu IP pública | naranja (proxy) o gris |
   | \`$VPN_DOMAIN\` | tu IP pública | **gris**: el proxy no deja pasar WireGuard (UDP) |
   | \`$PANEL_DOMAIN\` | $NGINX_IP | gris (Cloudflare no hace proxy a IPs privadas) |

   Si usas la nube naranja: SSL/TLS → **Full (strict)**.
3. **Asistente de Defguard:** abre https://$PANEL_DOMAIN desde tu LAN y rellena:

   | Pantalla | Valor |
   |---|---|
   | Certificate Authority | un nombre (p. ej. \"Defguard CA $SRV_ID\"), 10 años. Descarga un .pem: guárdalo como copia en \`infra/secrets/data/$SRV_ID/defguard-ca.pem\` (ver abajo) |
   | Edge / Gateway | se adoptan solos (\`edge:50051\`, \`gateway:50066\`). Si te los pide: dirección \`edge\` puerto 50051 y \`gateway\` puerto 50066; **no** ejecutes el comando docker que enseña, ya están desplegados |
   | Internal URL | https://$PANEL_DOMAIN · SSL: **Do not configure SSL** (lo pone nginx) |
   | External URL | https://$ENROLL_DOMAIN · SSL: **Do not configure SSL** |
   | Location: endpoint | \`$VPN_DOMAIN\` · puerto **$WG_PORT** (el formulario propone otro) |
   | Location: red interna | \`$vpn_gw\` · DNS vacío · Allowed IPs \`$LAN_CIDR\` |
   | Resto | lo que viene por defecto |

   **El .pem de la CA** es el certificado público de la autoridad interna de Defguard: lo usa
   para cifrar la conexión entre Core, Edge y Gateway. Como el HTTPS lo pone nginx con tus
   certificados, tus equipos y los clientes VPN **no** tienen que instalarlo. Guárdalo solo
   como copia de seguridad en \`infra/secrets/\`, que no va a git.

   Si sale \"adoption expired\": \`ssh $ADMIN_USER@$DEFGUARD_IP 'cd /opt/defguard && sudo docker compose restart edge gateway'\` y pulsa Retry.
4. **MFA:** tu perfil → **Details** → *Two-factor methods* → TOTP. Los códigos de recuperación
   se usan **de uno en uno** (cada uno sirve una vez): guárdalos en tu gestor.
   Después, si quieres MFA en la VPN: Locations → ⋯ → Edit → **Internal MFA**
   (entonces hay que conectar con la app de Defguard, no con la de WireGuard).
5. **Prueba la VPN** desde fuera (móvil con datos, sin WiFi): conecta y abre https://$PVE_IP:8006.
6. **Reinicia el host** cuando puedas, para cargar el kernel actualizado."
  fi
  ( umask 077
  cat > "$DATOS" <<EOF
# Datos de la instalación de $SRV_ID

Generado el $(date '+%Y-%m-%d %H:%M') por first-boot.sh. **Estado: $estado.**

> Llévate este archivo y bórralo del servidor. Desde tu ordenador:
> \`bash pve-bootstrap.sh\` → **Mi PC → Traer datos**, o a mano:
>
>     scp root@$PVE_IP:/root/INSTALACION-DATOS.md infra/secrets/data/$SRV_ID/
>     ssh root@$PVE_IP shred -u /root/INSTALACION-DATOS.md

## Estado

| | Paso |
|---|---|
$ROWS
## Accesos

| Qué | Usuario | Contraseña / token |
|---|---|---|
$accesos

## Servicios

| Servicio | Dirección |
|---|---|
$servicios

## Lo que falta (a mano)

$falta

## Si algo falló

$logs
$WORK_NOTE
EOF
  )
  grep -q INSTALACION-DATOS /etc/motd 2>/dev/null || \
    printf '\n  pve-bootstrap: lee /root/INSTALACION-DATOS.md, llévatelo y bórralo.\n\n' >> /etc/motd
}

cp "$0" "$WORK/first-boot.sh" 2>/dev/null

# --- 1. Internet ---------------------------------------------------------------
step "Esperando conexión a internet"
net=0
for _ in $(seq 1 60); do
  if curl -fsS -o /dev/null --max-time 5 http://download.proxmox.com/; then net=1; break; fi
  sleep 5
done
if [ "$net" = 1 ]; then ok "Conexión a internet"
else fail "Sin conexión a internet (revisa gateway $GATEWAY y DNS $DNS)"; write_datos; exit 1; fi

# --- 2. Repositorios y actualización --------------------------------------------
step "Repositorios"
for f in /etc/apt/sources.list.d/pve-enterprise.sources /etc/apt/sources.list.d/ceph.sources; do
  if [ -f "$f" ] && ! grep -q '^Enabled: false' "$f"; then sed -i '/^Types:/a Enabled: false' "$f"; fi
done
cat > /etc/apt/sources.list.d/pve-no-subscription.sources <<'EOF'
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: trixie
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
EOF
if retry apt-get update && retry apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold dist-upgrade; then
  ok "Repositorio no-subscription y sistema actualizado"
else
  fail "Actualización del sistema"
fi
apt-get install -y sudo || true

# --- 3. Usuario y SSH -----------------------------------------------------------
step "Usuario $ADMIN_USER y SSH"
id "$ADMIN_USER" >/dev/null 2>&1 || useradd -m -s /bin/bash "$ADMIN_USER"
usermod -aG sudo "$ADMIN_USER"
echo "$ADMIN_USER:$ADMIN_PW" | chpasswd
install -d -m 700 -o "$ADMIN_USER" -g "$ADMIN_USER" "/home/$ADMIN_USER/.ssh"
echo "$SSH_PUB_KEY" > "/home/$ADMIN_USER/.ssh/authorized_keys"
chown "$ADMIN_USER:$ADMIN_USER" "/home/$ADMIN_USER/.ssh/authorized_keys"
chmod 600 "/home/$ADMIN_USER/.ssh/authorized_keys"
cat > /etc/ssh/sshd_config.d/10-pve-bootstrap.conf <<'EOF'
PasswordAuthentication no
PermitRootLogin prohibit-password
EOF
if systemctl reload ssh; then ok "Usuario $ADMIN_USER y SSH solo con clave"; else fail "Configurar SSH"; fi

# --- 4. Usuarios de Proxmox y token ------------------------------------------------
step "Usuarios de Proxmox y token de Terraform"
if [ "$TIPO" = nodo ]; then
  # Al unirse al cluster, los usuarios y tokens de Proxmox pasan a ser los del principal
  ok "Nodo: usuarios de Proxmox y token de Terraform vienen de $PRINCIPAL_ID al unirlo al cluster"
else
pveum user add "$ADMIN_USER@pam" 2>/dev/null
pveum acl modify / --users "$ADMIN_USER@pam" --roles Administrator
pveum user add terraform@pve 2>/dev/null
pveum acl modify / --users terraform@pve --roles Administrator
pveum user token remove terraform@pve tf >/dev/null 2>&1
TV=$(pveum user token add terraform@pve tf --privsep 0 --output-format json 2>/dev/null \
     | perl -MJSON::PP -e 'local $/; my $d = decode_json(<STDIN>); print $d->{value}' 2>/dev/null)
if [ -n "$TV" ]; then TOKEN="terraform@pve!tf=$TV"; ok "Usuario web $ADMIN_USER@pam y token de Terraform"
else fail "Token de Terraform"; fi
fi

# --- 5. Almacenamiento e imágenes ---------------------------------------------------
step "Plantilla Debian 13 e imagen cloud"
pvesm set local --content iso,vztmpl,backup,import,snippets
# Solo plantillas de la arquitectura del servidor (la lista trae amd64 y arm64)
retry pveam update >/dev/null
TPL=$(pveam available --section system | awk -v a="_${ARCH}." '/debian-13-standard/ && index($2, a) {print $2}' | sort -V | tail -1)
if [ -n "$TPL" ] && retry pveam download local "$TPL"; then ok "Plantilla LXC $TPL"
else fail "Descargar plantilla LXC Debian 13"; fi

IMG=/var/lib/vz/import/debian-13-genericcloud-$ARCH.qcow2
mkdir -p /var/lib/vz/import
if retry wget -q -O "$IMG" "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-$ARCH.qcow2"; then
  ok "Imagen cloud de Debian 13"
else
  fail "Descargar imagen cloud de Debian 13"
fi

# --- 5b. Otros discos internos (EXTRA_DISKS=all) --------------------------------------
if [ "$EXTRA_DISKS" = all ]; then
  step "Otros discos internos"
  # Discos del sistema: los que tienen los volúmenes LVM de Proxmox
  sysd=""
  for pv in $(pvs --noheadings -o pv_name 2>/dev/null); do
    p=$(lsblk -ndo PKNAME "$pv" 2>/dev/null)
    sysd="$sysd ${p:-$(basename "$pv")}"
  done
  cand=""
  for dpath in /sys/block/*; do
    n="${dpath##*/}"
    case "$n" in loop*|ram*|sr*|zram*|dm-*|md*|fd*|nbd*|mmcblk*boot*|mmcblk*rpmb) continue ;; esac
    case " $sysd " in *" $n "*) continue ;; esac                         # disco del sistema
    [ "$(cat "$dpath/removable" 2>/dev/null)" = 1 ] && continue            # extraíble
    case "$(readlink -f "$dpath")" in */usb*) continue ;; esac             # USB (el pendrive)
    lsblk -nro MOUNTPOINT "/dev/$n" 2>/dev/null | grep -q . && continue  # algo montado
    [ "$(cat "$dpath/size" 2>/dev/null || echo 0)" -gt 2097152 ] || continue  # menos de 1 GiB
    cand="$cand $n"
  done
  if [ -z "$cand" ]; then
    ok "No hay otros discos internos que formatear"
  else
    msg="pve-bootstrap: se van a BORRAR estos discos:$cand  (apaga el servidor para cancelar)"
    echo "$msg"
    for t in 15 10 5; do printf '\n%s [%s s]\n' "$msg" "$t" > /dev/console 2>/dev/null; sleep 5; done
    i=0
    for n in $cand; do
      i=$((i + 1)); name="datos$i"; dev="/dev/$n"
      case "$n" in nvme*|mmcblk*) part="${dev}p1" ;; *) part="${dev}1" ;; esac
      gib=$(( $(cat "/sys/block/$n/size") * 512 / 1073741824 ))
      if wipefs -af "$dev"* >/dev/null 2>&1 && sgdisk -Z "$dev" >/dev/null 2>&1 \
         && sgdisk -n1:0:0 -t1:8300 -c1:"$name" "$dev" >/dev/null && partprobe "$dev" && udevadm settle \
         && mkfs.ext4 -q -F -L "$name" "$part"; then
        uuid=$(blkid -s UUID -o value "$part")
        mkdir -p "/mnt/$name"
        echo "UUID=$uuid /mnt/$name ext4 defaults,nofail 0 2" >> /etc/fstab
        systemctl daemon-reload
        if mount "/mnt/$name" && pvesm add dir "$name" --path "/mnt/$name" \
             --content images,rootdir,iso,vztmpl,backup,snippets --is_mountpoint yes; then
          ok "Disco $n ($gib GiB) → almacenamiento $name (/mnt/$name)"
        else
          fail "Montar o añadir $n como $name"
        fi
      else
        fail "Formatear el disco $n"
      fi
    done
  fi
fi

# --- 5c. Entradas de arranque huérfanas (UEFI) ---------------------------------------
# La placa base guarda en su memoria (NVRAM) entradas como "ubuntu" o "Windows Boot
# Manager" aunque su disco ya se haya borrado. Quito solo las que apuntan a una
# partición que ya no existe; nunca la de Proxmox, USB, red ni sistemas presentes.
if [ -d /sys/firmware/efi ] && command -v efibootmgr >/dev/null 2>&1; then
  step "Entradas de arranque antiguas (UEFI)"
  removed=""
  while IFS= read -r line; do
    num=$(printf '%s' "$line" | sed -n 's/^Boot\([0-9A-Fa-f]\{4\}\).*/\1/p')
    [ -n "$num" ] || continue
    uuid=$(printf '%s' "$line" | sed -n 's/.*HD([0-9]*,GPT,\([0-9A-Fa-f-]\{36\}\),.*/\1/p' | tr 'A-F' 'a-f')
    [ -n "$uuid" ] || continue                      # USB, red, shell UEFI...: no las toco
    [ -e "${PARTUUID_DIR:-/dev/disk/by-partuuid}/$uuid" ] && continue   # su partición existe
    label=$(printf '%s' "$line" | sed 's/^Boot[0-9A-Fa-f]\{4\}\*\{0,1\} *//; s/[[:space:]]*HD(.*//')
    if efibootmgr -q -b "$num" -B >/dev/null 2>&1; then removed="$removed \"$label\""; fi
  done <<EOF
$(efibootmgr -v 2>/dev/null)
EOF
  if [ -n "$removed" ]; then ok "Quitadas entradas de arranque de discos que ya no existen:$removed"
  else ok "Entradas de arranque UEFI en orden"; fi
fi

# --- 6-8. Defguard y nginx (solo servidores independientes) ---------------------------
if [ "$TIPO" != nodo ]; then
# --- 6. VM de Defguard ----------------------------------------------------------------
step "VM $DEFGUARD_VMID de Defguard"
mkdir -p /var/lib/vz/snippets
unb64 "$EMBED_USERDATA" "$WORK/ud.yaml"
sed -e "s|@@ADMIN_PW@@|$ADMIN_PW|g" -e "s|@@DB_PW@@|$DB_PW|g" "$WORK/ud.yaml" > /var/lib/vz/snippets/defguard-user.yaml
chmod 600 /var/lib/vz/snippets/defguard-user.yaml
rm -f "$WORK/ud.yaml"
if ! qm status "$DEFGUARD_VMID" >/dev/null 2>&1; then
  qm create "$DEFGUARD_VMID" --name defguard --memory 2048 --cores 2 --cpu x86-64-v2-AES \
    --ostype l26 --net0 "virtio,bridge=$BRIDGE" --scsihw virtio-scsi-pci \
    --serial0 socket --vga serial0 --agent enabled=1 --onboot 1 --startup order=1 \
  && qm set "$DEFGUARD_VMID" --scsi0 "$DATASTORE:0,import-from=$IMG,discard=on" \
  && qm resize "$DEFGUARD_VMID" scsi0 20G \
  && qm set "$DEFGUARD_VMID" --ide2 "$DATASTORE:cloudinit" --boot order=scsi0 \
  && qm set "$DEFGUARD_VMID" --ipconfig0 "ip=$DEFGUARD_IP/$PREFIX,gw=$GATEWAY" --nameserver "$DNS" \
       --cicustom "user=local:snippets/defguard-user.yaml"
fi
if qm start "$DEFGUARD_VMID" 2>/dev/null || qm status "$DEFGUARD_VMID" | grep -q running; then
  ok "VM de Defguard creada y arrancada"
else
  fail "Crear o arrancar la VM de Defguard"
fi

# --- 7. CT de nginx -------------------------------------------------------------------
step "CT $NGINX_VMID de nginx"
echo "$SSH_PUB_KEY" > "$WORK/key.pub"
if ! pct status "$NGINX_VMID" >/dev/null 2>&1; then
  pct create "$NGINX_VMID" "local:vztmpl/$TPL" --hostname nginx --cores 1 --memory 512 --swap 512 \
    --rootfs "$DATASTORE:8" --net0 "name=eth0,bridge=$BRIDGE,ip=$NGINX_IP/$PREFIX,gw=$GATEWAY" \
    --nameserver "$DNS" --unprivileged 1 --features nesting=1 --onboot 1 --startup order=2 \
    --password "$CT_ROOT_PW" --ssh-public-keys "$WORK/key.pub"
fi
pct start "$NGINX_VMID" 2>/dev/null
for _ in $(seq 1 30); do
  pct exec "$NGINX_VMID" -- getent hosts deb.debian.org >/dev/null 2>&1 && break
  sleep 3
done
if retry pct exec "$NGINX_VMID" -- bash -c 'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nginx openssl'; then
  pct exec "$NGINX_VMID" -- sed -i 's/^\s*# gzip_/\tgzip_/' /etc/nginx/nginx.conf
  pct exec "$NGINX_VMID" -- install -d -m 700 /etc/nginx/ssl
  if [ -n "$EMBED_FULLCHAIN" ] && [ -n "$EMBED_PRIVKEY" ]; then
    unb64 "$EMBED_FULLCHAIN" "$WORK/fullchain.pem"
    unb64 "$EMBED_PRIVKEY" "$WORK/privkey.pem"
    pct push "$NGINX_VMID" "$WORK/fullchain.pem" /etc/nginx/ssl/fullchain.pem --perms 0644
    pct push "$NGINX_VMID" "$WORK/privkey.pem" /etc/nginx/ssl/privkey.pem --perms 0600
    rm -f "$WORK/fullchain.pem" "$WORK/privkey.pem"
  else
    CERT_MODE="AUTOFIRMADO temporal (cámbialo con update-certs.yml)"
    pct exec "$NGINX_VMID" -- openssl req -x509 -nodes -newkey rsa:2048 -days 365 \
      -subj "/CN=$PANEL_DOMAIN" -addext "subjectAltName=DNS:$ENROLL_DOMAIN,DNS:$PANEL_DOMAIN" \
      -keyout /etc/nginx/ssl/privkey.pem -out /etc/nginx/ssl/fullchain.pem
  fi
  unb64 "$EMBED_NGINX" "$WORK/defguard.conf"
  pct push "$NGINX_VMID" "$WORK/defguard.conf" /etc/nginx/sites-available/defguard.conf
  pct exec "$NGINX_VMID" -- ln -sf /etc/nginx/sites-available/defguard.conf /etc/nginx/sites-enabled/defguard.conf
  pct exec "$NGINX_VMID" -- rm -f /etc/nginx/sites-enabled/default
  if pct exec "$NGINX_VMID" -- bash -c 'nginx -t && systemctl reload nginx'; then
    ok "CT de nginx con $CERT_MODE"
  else
    fail "Configuración de nginx (nginx -t)"
  fi
else
  fail "Instalar nginx en el CT (¿sin red en el CT?)"
fi

# --- 8. Esperar a Defguard ------------------------------------------------------------
step "Esperando a que Defguard responda (puede tardar 10-15 min)"
up=0
for _ in $(seq 1 120); do
  if curl -s -o /dev/null --max-time 5 "http://$DEFGUARD_IP:8000/"; then up=1; break; fi
  sleep 10
done
if [ "$up" = 1 ]; then ok "Defguard responde en $DEFGUARD_IP:8000"
else fail "Defguard no responde tras 20 min (mira cloud-init en la VM)"; fi

if curl -sk -o /dev/null --max-time 5 --resolve "$PANEL_DOMAIN:443:$NGINX_IP" "https://$PANEL_DOMAIN/"; then
  ok "nginx sirve el panel de Defguard"
else
  fail "nginx no responde para $PANEL_DOMAIN"
fi
else
  ok "Nodo: sin Defguard ni nginx (están en $PRINCIPAL_ID)"
fi

# --- 9. Resultado -----------------------------------------------------------------------
# La carpeta de trabajo tiene una copia de este script con tu certificado y su clave
# privada dentro. Si todo fue bien se borra; si algo falló se deja para poder repetirlo.
if [ "$FAILED" = 0 ]; then
  rm -rf "$WORK"
  WORK_NOTE="- La carpeta de trabajo \`$WORK\` (con la clave del certificado) se ha borrado sola."
else
  WORK_NOTE="- Puedes repetir este script: \`bash $WORK/first-boot.sh\`
- Cuando todo funcione, borra \`$WORK\`: guarda la clave privada de tu certificado (\`rm -rf $WORK\`)."
fi
step "Escribiendo $DATOS"
write_datos
echo "Terminado. Fallos: $FAILED"
