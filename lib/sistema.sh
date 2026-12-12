# shellcheck shell=bash
# =============================================================================
#  lib/sistema.sh — Sistema y herramientas: sistema operativo, programas disponibles, rutas y sumas
#  Lo carga pve-bootstrap.sh; no se ejecuta solo.
# =============================================================================

detect_os() {
  case "$(uname -s 2>/dev/null)" in
    Darwin) OS_KIND="mac";   OS_NAME="macOS $(sw_vers -productVersion 2>/dev/null)" ;;
    Linux)
      if grep -qi microsoft /proc/version 2>/dev/null; then OS_KIND="wsl"; else OS_KIND="linux"; fi
      OS_NAME=$( . /etc/os-release 2>/dev/null && printf '%s' "${PRETTY_NAME:-Linux}" )
      [ -z "$OS_NAME" ] && OS_NAME="Linux"
      [ "$OS_KIND" = wsl ] && OS_NAME="$OS_NAME (WSL)" ;;
    MINGW*|MSYS*)  OS_KIND="win"; OS_NAME="Windows (Git Bash)" ;;
    CYGWIN*)       OS_KIND="win"; OS_NAME="Windows (Cygwin)" ;;
    *)             OS_KIND="other"; OS_NAME="$(uname -s 2>/dev/null)" ;;
  esac
  BASH_SHORT="${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"
}

PY=""
find_python() {
  for p in python3 python; do
    if command -v "$p" >/dev/null 2>&1 && "$p" -c 'import sys; sys.exit(0 if sys.version_info[0]==3 else 1)' 2>/dev/null; then
      PY="$p"; return 0
    fi
  done
  return 1
}

has() { command -v "$1" >/dev/null 2>&1; }

check_tools() {
  HAS_SSHKEYGEN=0; has ssh-keygen && HAS_SSHKEYGEN=1
  HAS_OPENSSL=0;   has openssl && HAS_OPENSSL=1
  find_python
  TOOLS_OK=1
  [ "$HAS_SSHKEYGEN" = 1 ] && has curl || TOOLS_OK=0
}

expand_path() { case "$1" in "~"/*) printf '%s' "$HOME/${1#\~/}" ;; *) printf '%s' "$1" ;; esac; }

to_win() { if has cygpath; then cygpath -w "$1"; else printf '%s' "$1"; fi; }

sha256_of() {
  if has sha256sum; then sha256sum "$1" | cut -d' ' -f1
  elif has shasum; then shasum -a 256 "$1" | cut -d' ' -f1
  else openssl dgst -sha256 "$1" 2>/dev/null | sed 's/.*= //'; fi
}

b64() { base64 < "$1" | tr -d '\n\r'; }

tf_arch() { case "$(uname -m)" in x86_64|amd64) echo amd64 ;; arm64|aarch64) echo arm64 ;; *) echo amd64 ;; esac; }
