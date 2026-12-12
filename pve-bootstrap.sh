#!/usr/bin/env bash
# =============================================================================
#  pve-bootstrap.sh — Proxmox + Defguard instalados desde una sola ISO
#
#  Servidores   uno o varios: pve-bootstrap.env es el 01, pve-bootstrap-02.env el 02...
#               cada uno es independiente (con su Defguard y nginx) o un nodo
#               que se une al cluster de otro. Crea la ISO de cada uno.
#  Mi PC        Terraform, Ansible y SSH · traer los datos de cada servidor
#               tras instalar · unir los nodos a su cluster
#
#  Funciona en Linux, macOS (bash 3.2) y Windows (Git Bash o WSL).
#  No usa sudo sin preguntarte y solo escribe en ./infra (y en ~/.ssh si le
#  pides crear la clave o añadir los accesos).
#
#  Uso:  bash pve-bootstrap.sh [--config pve-bootstrap.env] [--auto] [--simple] [--no-color]
#
#  Licencia MIT. https://github.com/<tu-usuario>/pve-bootstrap
# =============================================================================

VERSION="3.0"
shopt -u patsub_replacement 2>/dev/null || true

MODE=""
SIMPLE="${PVE_BOOTSTRAP_SIMPLE:-0}"
CONFIG_ARG=""
SOLO_CONFIG=0
while [ $# -gt 0 ]; do
  arg="$1"; shift
  case "$arg" in
    --config)   CONFIG_ARG="${1:-}"; shift
                [ -n "$CONFIG_ARG" ] || { echo "--config necesita un archivo"; exit 1; } ;;
    --config=*) CONFIG_ARG="${arg#--config=}" ;;
    --solo-config) SOLO_CONFIG=1 ;;
    --auto)     MODE="auto" ;;
    --simple)   SIMPLE=1 ;;
    --no-color) NO_COLOR=1 ;;
    -h|--help)
      cat <<'EOF'
pve-bootstrap.sh — Proxmox + Defguard instalados desde una sola ISO

  --config F  valida el archivo F (y que no choque con los demás .env),
              genera su carpeta en infra y crea su ISO
              (copia pve-bootstrap.env.example a pve-bootstrap.env y rellénalo)
  --solo-config  valida TODOS los .env (o solo F con --config) y regenera
              infra, sin crear ninguna ISO
  --auto      añadir servidor con valores típicos; solo pregunta lo imprescindible
  --simple    menús con números en vez de flechas (útil en Windows)
  --no-color  sin colores (también con NO_COLOR=1)

Varios servidores: pve-bootstrap.env es el 01 (pve01), pve-bootstrap-02.env el 02...
Lo que se genera:
  ./iac/              Terraform y Ansible: donde trabajas (el script no pisa tus cambios)
  ./infra/bootstrap/  lo que va dentro de la ISO de cada servidor (se rehace al guardar)
  ./infra/secrets/    certificados, ISOs, contraseñas y tokens
Las dos carpetas están en el .gitignore del proyecto.
EOF
      exit 0 ;;
    *) printf 'Opción desconocida: %s (usa --help)\n' "$arg"; exit 1 ;;
  esac
done
[ -t 0 ] || SIMPLE=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TPL_DIR="$SCRIPT_DIR/templates"
CFG_FILE="$(pwd)/pve-bootstrap.env"
[ -n "$CONFIG_ARG" ] && case "$CONFIG_ARG" in /*) CFG_FILE="$CONFIG_ARG" ;; *) CFG_FILE="$(pwd)/$CONFIG_ARG" ;; esac
# Carpeta donde están los .env: pve-bootstrap.env (servidor 01), pve-bootstrap-02.env (02)...
CFG_DIR="$(dirname "$CFG_FILE")"
INFRA_DIR="$(pwd)/infra"           # lo que genera el script: README.md, bootstrap/ y secrets/
SECRETS_DIR="$INFRA_DIR/secrets"   # certs/, isos/ y data/NN-nombre/
IAC_DIR="$(pwd)/iac"               # tu entorno de trabajo: terraform/ y ansible/

# --- Partes del script (lib/) --------------------------------------------------
for part in ui sistema validar config preguntas generar servidores iso mipc cluster; do
  [ -f "$SCRIPT_DIR/lib/$part.sh" ] \
    || { echo "No encuentro $SCRIPT_DIR/lib/$part.sh (clona el repo completo)"; exit 1; }
  # shellcheck source=/dev/null
  . "$SCRIPT_DIR/lib/$part.sh"
done

# --- Programa principal y menús -------------------------------------------------
main() {
  detect_os
  check_tools
  if [ -n "$CONFIG_ARG" ] && [ -z "$(env_num "$CFG_FILE")" ]; then
    die "El archivo tiene que llamarse pve-bootstrap.env (servidor 01) o pve-bootstrap-02.env, -03.env..."
  fi
  # --solo-config: valida y genera infra/ (todos los .env, o el de --config), sin ISO
  if [ "$SOLO_CONFIG" = 1 ]; then
    CUR_SECTION=""; header
    if [ -n "$CONFIG_ARG" ]; then
      [ -f "$CFG_FILE" ] || die "No existe $CFG_FILE"
      generate_from_files "$CFG_FILE"; exit $?
    fi
    local all=() f
    while IFS= read -r f; do [ -n "$f" ] && all+=("$f"); done < <(env_files)
    [ ${#all[@]} -gt 0 ] || die "No hay ningún .env (copia pve-bootstrap.env.example a pve-bootstrap.env y rellénalo)."
    generate_from_files "${all[@]}"; exit $?
  fi
  # --config: valida el archivo, genera su carpeta y crea su ISO
  if [ -n "$CONFIG_ARG" ]; then
    [ -f "$CFG_FILE" ] || die "No existe $CFG_FILE (copia pve-bootstrap.env.example a pve-bootstrap.env y rellénalo)."
    CUR_SECTION=""; header
    generate_from_files "$CFG_FILE" || exit 1
    make_isos "$CFG_FILE"; exit 0
  fi
  alt_on
  if [ "$MODE" = auto ]; then MODE=""; do_add auto; fi
  while :; do
    CUR_SECTION=""; header
    show_status
    menu "¿Qué quieres hacer?" \
      "Servidores|añadir, editar y crear las ISOs" \
      "Mi PC|preparar, traer datos y unir nodos" \
      "Salir|"
    case "$MENU_RESULT" in
      0) menu_servidores ;;
      1) menu_mipc ;;
      *) alt_off; exit 0 ;;
    esac
  done
}

# Submenús del menú principal. "Volver" (o cualquier otra salida) regresa al principal
menu_servidores() {
  CUR_SECTION=""; header
  show_status
  menu "¿Qué hago?" \
    "Añadir servidor|independiente o nodo de un cluster; guardo y creo su ISO" \
    "Editar un servidor|vuelvo a preguntar con sus datos y rehago su ISO" \
    "Crear ISOs desde los .env|valido todos y creo las que elijas" \
    "Volver|al menú principal"
  case "$MENU_RESULT" in
    0) do_add ;;
    1) do_edit ;;
    2) do_isos ;;
  esac
}

menu_mipc() {
  CUR_SECTION=""; header
  show_status
  menu "¿Qué hago?" \
    "Preparar mi PC|Terraform, Ansible, SSH" \
    "Traer datos|contraseñas y token de cada servidor tras instalar" \
    "Unir nodos al cluster|cada nodo con su servidor principal" \
    "Volver|al menú principal"
  case "$MENU_RESULT" in
    0) do_prep_pc ;;
    1) do_fetch ;;
    2) do_cluster ;;
  esac
}

main "$@"
