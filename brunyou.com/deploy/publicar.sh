#!/usr/bin/env bash
# Publica uma nova versão da landing, do seu computador para a VPS.
#   ./deploy/publicar.sh deploy@IP_DA_VPS [porta_ssh]
# Envia public/ para uma pasta nova, troca o link "current" de uma vez e guarda as 5 últimas versões.
# Para voltar à versão anterior: ./deploy/publicar.sh deploy@IP --voltar
set -euo pipefail

DESTINO=${1:?"uso: ./deploy/publicar.sh deploy@IP_DA_VPS [porta_ssh] | --voltar"}
PORTA=22; VOLTAR=0
for arg in "${@:2}"; do
  case "$arg" in --voltar) VOLTAR=1 ;; *) PORTA=$arg ;; esac
done
BASE=/var/www/brunyou.com
PUBLICO="$(cd "$(dirname "$0")/.." && pwd)/public"
SSH=(ssh -p "$PORTA" "$DESTINO")

if [ "$VOLTAR" -eq 1 ]; then
  "${SSH[@]}" "set -e; cd $BASE/releases; atual=\$(basename \$(readlink -f $BASE/current)); anterior=\$(ls -1 | grep -v '^\\.' | sort | grep -B1 \"^\$atual\$\" | head -1); [ \"\$anterior\" != \"\$atual\" ] || { echo 'Não há versão anterior.'; exit 1; }; ln -sfn $BASE/releases/\$anterior $BASE/.novo && mv -Tf $BASE/.novo $BASE/current; echo \"Voltou para \$anterior\""
  exit 0
fi

[ -f "$PUBLICO/index.html" ] || { echo "Não achei $PUBLICO/index.html" >&2; exit 1; }
versao=$(date -u +%Y%m%d-%H%M%S)
anterior=$("${SSH[@]}" "readlink -f $BASE/current 2>/dev/null || true")

echo "Enviando versão $versao..."
link=(); [ -n "$anterior" ] && link=(--link-dest="$anterior")
rsync -rltz --delete --chmod=D755,F644 "${link[@]}" -e "ssh -p $PORTA" "$PUBLICO/" "$DESTINO:$BASE/releases/.envio-$versao/"

"${SSH[@]}" "set -e
  cd $BASE/releases
  test -f .envio-$versao/index.html
  mv .envio-$versao $versao
  ln -sfn $BASE/releases/$versao $BASE/.novo && mv -Tf $BASE/.novo $BASE/current
  ls -1 | grep -v '^\\.' | sort | head -n -5 | xargs -r rm -rf
  echo \"No ar: \$(readlink -f $BASE/current)\""

echo "Confira: https://brunyou.com"
if codigo=$(curl -fsS -o /dev/null -w "%{http_code}" --max-time 10 https://brunyou.com 2>/dev/null); then echo "brunyou.com respondeu HTTP $codigo"; fi
