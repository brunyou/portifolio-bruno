#!/usr/bin/env bash
# Instalação única da landing brunyou.com na VPS. Rode como root, de dentro da pasta brunyou-site:
#   sudo bash deploy/instalar-na-vps.sh
# Não mexe nas configurações do Agendarium: cria só um site novo no Nginx.
set -euo pipefail

DOMINIO=brunyou.com
BASE=/var/www/brunyou.com
CONF_ORIGEM="$(cd "$(dirname "$0")" && pwd)/brunyou.com.conf"
PUBLICO="$(cd "$(dirname "$0")/.." && pwd)/public"
DISPONIVEL=/etc/nginx/sites-available/brunyou.com
ATIVO=/etc/nginx/sites-enabled/brunyou.com
DONO=${DONO:-deploy}

falhar() { echo "ERRO: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || falhar "rode como root (sudo bash deploy/instalar-na-vps.sh)."
command -v nginx >/dev/null || falhar "Nginx não encontrado."
[ -f "$CONF_ORIGEM" ] || falhar "não achei $CONF_ORIGEM."
[ -f "$PUBLICO/index.html" ] || falhar "não achei $PUBLICO/index.html."
id "$DONO" >/dev/null 2>&1 || falhar "usuário '$DONO' não existe. Rode com DONO=seu_usuario sudo -E bash deploy/instalar-na-vps.sh"

# 1. Não sobrescrever outro site que já responda por brunyou.com.
conflito=$(grep -lE "server_name[^;]*[[:space:]](www\.)?brunyou\.com[[:space:];]" /etc/nginx/sites-enabled/* /etc/nginx/conf.d/*.conf 2>/dev/null \
  | xargs -r -n1 readlink -f | grep -v "^$(readlink -f "$DISPONIVEL" 2>/dev/null || echo /nada)$" || true)
if [ -n "$conflito" ]; then
  echo "Já existe configuração do Nginx respondendo por brunyou.com:" >&2
  echo "$conflito" >&2
  falhar "revise ou desative esse arquivo antes de continuar. Nada foi alterado."
fi

# 2. Pastas: releases/<data> e o link current, que o Nginx serve.
install -d -m 755 -o "$DONO" -g "$DONO" "$BASE" "$BASE/releases"
if [ ! -e "$BASE/current" ]; then
  primeira="$BASE/releases/$(date -u +%Y%m%d-%H%M%S)"
  install -d -m 755 -o "$DONO" -g "$DONO" "$primeira"
  cp -r "$PUBLICO/." "$primeira/"
  chown -R "$DONO:$DONO" "$primeira"
  find "$primeira" -type d -exec chmod 755 {} + ; find "$primeira" -type f -exec chmod 644 {} +
  ln -sfn "$primeira" "$BASE/current"
  chown -h "$DONO:$DONO" "$BASE/current"
  echo "Primeira versão copiada para $primeira"
fi

# 3. Site no Nginx, com volta automática se o teste falhar.
backup=""
[ -f "$DISPONIVEL" ] && { install -d -m 700 /root/brunyou-nginx-backups; backup="/root/brunyou-nginx-backups/brunyou.com.$(date +%s)"; cp "$DISPONIVEL" "$backup"; }
cp "$CONF_ORIGEM" "$DISPONIVEL"
ln -sfn "$DISPONIVEL" "$ATIVO"
if ! nginx -t; then
  if [ -n "$backup" ]; then cp "$backup" "$DISPONIVEL"; else rm -f "$DISPONIVEL" "$ATIVO"; fi
  falhar "nginx -t falhou; a configuração anterior foi restaurada."
fi
systemctl reload nginx 2>/dev/null || nginx -s reload
echo "Nginx recarregado com o site $DOMINIO (HTTP)."

# 4. DNS: confere se brunyou.com e www apontam para esta máquina.
ip_publico=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}' || true)
dns_ok=1
for nome in "$DOMINIO" "www.$DOMINIO"; do
  ips=$( (getent ahostsv4 "$nome" || true) | awk '{print $1}' | sort -u | tr '\n' ' ')
  if echo " $ips" | grep -q " $ip_publico "; then
    echo "DNS ok: $nome -> $ip_publico"
  else
    echo "AVISO: $nome aponta para [${ips:-nada}], e esta VPS é $ip_publico."
    dns_ok=0
  fi
done

# 5. HTTPS com Certbot (o mesmo usado no agendarium.brunyou.com).
if [ "$dns_ok" -eq 1 ] && command -v certbot >/dev/null; then
  extra=()
  [ -n "${EMAIL:-}" ] && extra=(-m "$EMAIL") || extra=(--register-unsafely-without-email)
  if certbot --nginx -d "$DOMINIO" -d "www.$DOMINIO" --redirect --non-interactive --agree-tos "${extra[@]}"; then
    echo "HTTPS ativo: https://$DOMINIO"
  else
    echo "Certbot não concluiu. Rode depois: certbot --nginx -d $DOMINIO -d www.$DOMINIO --redirect"
  fi
else
  echo "HTTPS pendente. Quando o DNS apontar para $ip_publico, rode:"
  echo "  certbot --nginx -d $DOMINIO -d www.$DOMINIO --redirect"
fi

echo
echo "Pronto. Atualizações futuras: do seu computador, ./deploy/publicar.sh $DONO@$ip_publico"
