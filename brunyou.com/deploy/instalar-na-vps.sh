#!/usr/bin/env bash
# Atalho: o instalador é o instalar-na-vps.py (Python 3, já presente no Ubuntu).
#   sudo bash brunyou.com/deploy/instalar-na-vps.sh --verificar   # só testa; não muda nada
#   sudo bash brunyou.com/deploy/instalar-na-vps.sh
exec python3 "$(cd "$(dirname "$0")" && pwd)/instalar-na-vps.py" "$@"
