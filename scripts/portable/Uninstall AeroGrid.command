#!/bin/zsh
set -eu
cd "${0:A:h}"
finish() { echo; read -r '?Presioná Retorno para cerrar el desinstalador.' || true }
trap finish EXIT
echo 'Elegí Salir de AeroGrid en la barra de menús antes de continuar.'
python3 scripts/uninstall.py
