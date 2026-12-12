#!/bin/zsh
set -eu
cd "${0:A:h}"

finish() { echo; read -r '?Presioná Retorno para cerrar el instalador.' || true }
trap finish EXIT
if [[ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null || true)" != 1 ]]; then
    echo 'Esta versión requiere una Mac con Apple Silicon (M1 o posterior).'
    exit 1
fi
if (( ${$(/usr/bin/sw_vers -productVersion)%%.*} < 14 )); then
    echo 'Esta versión requiere macOS 14 o posterior.'
    exit 1
fi
if ! command -v python3 >/dev/null || ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))'; then
    echo 'El instalador requiere Python 3.9 o posterior.'
    exit 1
fi
if [[ ! -d "$HOME/Applications/AeroGrid.app" ]] && ! python3 scripts/setup-signing.py --status; then
    echo 'Opcional: AeroGrid puede crear una identidad de firma local en tu llavero.'
    echo 'Permite conservar la aprobación de Accesibilidad entre compilaciones en esta Mac.'
    echo 'Sin ella, macOS puede volver a pedirte permiso después de actualizar.'
    read -r '?¿Crear la identidad local de AeroGrid? [s/N] ' reply
    if [[ "$reply" == [sSyY] ]]; then
        python3 scripts/setup-signing.py
    fi
fi
echo 'Instalando AeroGrid para tu usuario. Se guardará una copia de la configuración.'
python3 scripts/install.py
echo 'Activá AeroGrid y AeroGrid Backend en Ajustes del Sistema > Privacidad y seguridad > Accesibilidad.'
echo 'Después elegí Recuperar en AeroGrid. Consultá README.txt para configurar los gestos.'
open "$HOME/Applications/AeroGrid.app"
