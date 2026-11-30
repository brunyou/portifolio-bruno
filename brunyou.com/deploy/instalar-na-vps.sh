#!/usr/bin/env bash
# Instalação única da landing brunyou.com numa VPS que JÁ TEM Nginx com outros sites.
#
#   sudo bash brunyou.com/deploy/instalar-na-vps.sh --verificar   # só testa; não muda nada no servidor
#   sudo EMAIL=seu@email.com bash brunyou.com/deploy/instalar-na-vps.sh
#
# Garantias:
# - Não edita nenhum arquivo de outro site; só cria /etc/nginx/sites-available/brunyou.com e o link em sites-enabled.
# - Testa a configuração numa CÓPIA de /etc/nginx antes de tocar no Nginx real.
# - Faz backup completo de /etc/nginx antes de qualquer mudança.
# - Usa reload (sem derrubar conexões), nunca restart nem stop.
# - Confere os outros sites (ex.: agendarium.brunyou.com) antes e depois; se algum piorar, desfaz tudo e recarrega.
# - Para sem mudar nada se outro site já responder por brunyou.com ou www.brunyou.com.
set -euo pipefail

DOMINIO=brunyou.com
BASE=/var/www/brunyou.com
AQUI="$(cd "$(dirname "$0")" && pwd)"
CONF_ORIGEM="$AQUI/brunyou.com.conf"
PUBLICO="$(cd "$AQUI/.." && pwd)/public"
DISPONIVEL=/etc/nginx/sites-available/brunyou.com
ATIVO=/etc/nginx/sites-enabled/brunyou.com
DONO=${DONO:-deploy}
BACKUPS=/root/brunyou-nginx-backups
MARCA='# brunyou-landing: gerenciado por'
SO_VERIFICAR=0; [ "${1:-}" = "--verificar" ] && SO_VERIFICAR=1

falhar() { echo; echo "ERRO: $*" >&2; exit 1; }
passo()  { echo; echo "== $*"; }

[ "$(id -u)" -eq 0 ] || falhar "rode como root (sudo)."
command -v nginx >/dev/null || falhar "Nginx não encontrado."
command -v curl  >/dev/null || falhar "curl não encontrado."
[ -f "$CONF_ORIGEM" ] || falhar "não achei $CONF_ORIGEM."
[ -f "$PUBLICO/index.html" ] || falhar "não achei $PUBLICO/index.html."
id "$DONO" >/dev/null 2>&1 || falhar "usuário '$DONO' não existe. Rode com DONO=seu_usuario."

# --- 1. Estado atual -------------------------------------------------------
passo "Conferindo o Nginx atual"
nginx -t >/dev/null 2>&1 || falhar "o Nginx atual já não passa no 'nginx -t'. Corrija isso antes; nada foi alterado."
systemctl is-active --quiet nginx 2>/dev/null || pgrep -x nginx >/dev/null || falhar "o Nginx não está rodando; nada foi alterado."
grep -qE '^[[:space:]]*include[[:space:]]+/etc/nginx/sites-enabled/\*' /etc/nginx/nginx.conf \
  || falhar "o nginx.conf não inclui /etc/nginx/sites-enabled/*. Me avise para adaptar; nada foi alterado."
echo "Nginx ok e carregando sites-enabled."

# Um arquivo chamado brunyou.com que não foi criado por este instalador é de outra pessoa: não sobrescrever.
for f in "$DISPONIVEL" "$ATIVO"; do
  if [ -e "$f" ] && ! grep -q "^$MARCA" "$f" 2>/dev/null; then
    falhar "$f já existe e não foi criado por este instalador. Não vou sobrescrever; nada foi alterado."
  fi
done
# Arquivos ativos criados por este instalador (ficam fora da lista de vizinhos).
NOSSOS=""
for f in /etc/nginx/sites-enabled/* /etc/nginx/conf.d/*.conf; do
  [ -f "$f" ] && grep -q "^$MARCA" "$f" && NOSSOS="$NOSSOS $f"
done

# Outros server_name ativos, exceto o nosso.
mapfile -t VIZINHOS < <(nginx -T 2>/dev/null | awk -v nossos="$NOSSOS" '
  /^# configuration file / { arq=$4; sub(":$","",arq); next }
  index(" " nossos " ", " " arq " ") { next }
  { linha=$0; sub(/#.*/,"",linha)
    while (match(linha, /server_name[ \t]+[^;]*;/)) {
      nomes=substr(linha, RSTART+11, RLENGTH-12); linha=substr(linha, RSTART+RLENGTH)
      n=split(nomes, v, /[ \t]+/)
      for (i=1;i<=n;i++) if (v[i]!="" && v[i]!="_" && v[i]!~/[*~]/ && v[i]!="localhost") print v[i] } }' | sort -u)

conflito=$(printf '%s\n' "${VIZINHOS[@]}" | grep -xE "(www\.)?brunyou\.com" || true)
if [ -n "$conflito" ]; then
  echo "Já existe site do Nginx respondendo por: $conflito"
  nginx -T 2>/dev/null | awk '/^# configuration file /{a=$4} /server_name[^;]*[ \t](www\.)?brunyou\.com[; \t]/{print "  em " a}' | sort -u
  falhar "não vou sobrescrever. Nada foi alterado."
fi
echo "Nenhum outro site responde por brunyou.com. Sites ativos que serão conferidos: ${VIZINHOS[*]:-nenhum}"

# Mede como cada site responde agora (via 127.0.0.1, sem depender de DNS).
medir() {
  local nome=$1 http https
  http=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 -H "Host: $nome" http://127.0.0.1/ || true)
  https=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 8 --resolve "$nome:443:127.0.0.1" "https://$nome/" || true)
  echo "$http/$https"
}
piorou() {  # antes depois -> 0 se piorou (respondia <500 e agora não responde ou dá 5xx)
  local a=$1 d=$2 i
  for i in 1 2; do
    local ca cd; ca=$(echo "$a" | cut -d/ -f$i); cd=$(echo "$d" | cut -d/ -f$i)
    if [[ "$ca" =~ ^[1-4] ]] && ! [[ "$cd" =~ ^[1-4] ]]; then return 0; fi
  done
  return 1
}
declare -A ANTES
for n in "${VIZINHOS[@]}"; do ANTES[$n]=$(medir "$n"); echo "  $n: HTTP/HTTPS = ${ANTES[$n]}"; done

# --- 2. Teste numa cópia de /etc/nginx -------------------------------------
passo "Testando a configuração nova numa cópia (o Nginx real não é tocado)"
COPIA=$(mktemp -d /tmp/brunyou-nginx-teste.XXXXXX)
trap 'rm -rf "$COPIA"' EXIT
cp -a /etc/nginx/. "$COPIA/"
grep -rlZ '/etc/nginx' "$COPIA" 2>/dev/null | xargs -0 -r sed -i "s#/etc/nginx#$COPIA#g"
cp "$CONF_ORIGEM" "$COPIA/sites-available/brunyou.com"
ln -sfn "$COPIA/sites-available/brunyou.com" "$COPIA/sites-enabled/brunyou.com"
nginx -t -c "$COPIA/nginx.conf" 2>&1 | sed 's/^/  /' || true
nginx -t -c "$COPIA/nginx.conf" >/dev/null 2>&1 || falhar "a configuração nova não passou no teste da cópia. Nada foi alterado."
echo "Teste da cópia ok."

if [ "$SO_VERIFICAR" -eq 1 ]; then
  passo "Modo --verificar: nada foi alterado no servidor."
  echo "A instalação criaria:"
  echo "  $DISPONIVEL e o link $ATIVO"
  echo "  $BASE (dono: $DONO) com a primeira versão do site"
  echo "e depois rodaria 'systemctl reload nginx' e conferiria de novo: ${VIZINHOS[*]:-nenhum}"
  exit 0
fi

# --- 3. Backup e pastas ----------------------------------------------------
passo "Backup de /etc/nginx"
install -d -m 700 "$BACKUPS"
BACKUP="$BACKUPS/etc-nginx-$(date +%Y%m%d-%H%M%S).tar.gz"
tar -czf "$BACKUP" -C /etc nginx
echo "Backup: $BACKUP"

desfazer() {
  echo; echo "Desfazendo: restaurando /etc/nginx do backup e recarregando..." >&2
  rm -f "$ATIVO" "$DISPONIVEL"
  tar -xzf "$BACKUP" -C /etc
  if nginx -t >/dev/null 2>&1; then systemctl reload nginx 2>/dev/null || nginx -s reload; fi
  echo "Configuração anterior restaurada." >&2
}

passo "Pasta do site"
install -d -m 755 -o "$DONO" -g "$DONO" "$BASE" "$BASE/releases"
if [ ! -e "$BASE/current" ]; then
  primeira="$BASE/releases/$(date -u +%Y%m%d-%H%M%S)-inicial"
  install -d -m 755 -o "$DONO" -g "$DONO" "$primeira"
  cp -r "$PUBLICO/." "$primeira/"
  chown -R "$DONO:$DONO" "$primeira"
  find "$primeira" -type d -exec chmod 755 {} + ; find "$primeira" -type f -exec chmod 644 {} +
  ln -sfn "$primeira" "$BASE/current"; chown -h "$DONO:$DONO" "$BASE/current"
  echo "Primeira versão em $primeira"
else
  echo "$BASE/current já existe; mantido."
fi

# --- 4. Ativar no Nginx real ----------------------------------------------
passo "Ativando brunyou.com no Nginx (reload, sem derrubar conexões)"
cp "$CONF_ORIGEM" "$DISPONIVEL"
ln -sfn "$DISPONIVEL" "$ATIVO"
if ! nginx -t; then desfazer; falhar "nginx -t falhou no servidor real."; fi
systemctl reload nginx 2>/dev/null || nginx -s reload
sleep 2

conferir_vizinhos() {
  local ruim=0 n depois
  for n in "${VIZINHOS[@]}"; do
    depois=$(medir "$n")
    if piorou "${ANTES[$n]}" "$depois"; then echo "  PIOROU $n: antes ${ANTES[$n]}, agora $depois"; ruim=1
    else echo "  ok $n: antes ${ANTES[$n]}, agora $depois"; fi
  done
  return $ruim
}
echo "Conferindo os outros sites:"
if ! conferir_vizinhos; then desfazer; falhar "algum site piorou após o reload; tudo foi desfeito."; fi
codigo=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 -H "Host: $DOMINIO" http://127.0.0.1/ || true)
[ "$codigo" = 200 ] || { desfazer; falhar "brunyou.com respondeu $codigo em vez de 200; tudo foi desfeito."; }
echo "brunyou.com respondendo 200 em HTTP."

# --- 5. DNS e HTTPS --------------------------------------------------------
passo "DNS"
ip_publico=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}' || true)
dns_ok=1
for nome in "$DOMINIO" "www.$DOMINIO"; do
  ips=$( (getent ahostsv4 "$nome" || true) | awk '{print $1}' | sort -u | tr '\n' ' ')
  if echo " $ips" | grep -q " $ip_publico "; then echo "ok: $nome -> $ip_publico"
  else echo "AVISO: $nome aponta para [${ips:-nada}]; esta VPS é $ip_publico."; dns_ok=0; fi
done

passo "HTTPS"
if [ "${SEM_CERTBOT:-0}" = 1 ]; then
  echo "Pulado (SEM_CERTBOT=1). Depois rode: certbot --nginx -d $DOMINIO -d www.$DOMINIO --redirect"
elif [ "$dns_ok" -eq 1 ] && command -v certbot >/dev/null; then
  # Certbot só edita o bloco de brunyou.com; backup do estado com HTTP antes dele.
  BACKUP_HTTP="$BACKUPS/etc-nginx-$(date +%Y%m%d-%H%M%S)-antes-certbot.tar.gz"
  tar -czf "$BACKUP_HTTP" -C /etc nginx
  extra=(--register-unsafely-without-email); [ -n "${EMAIL:-}" ] && extra=(-m "$EMAIL")
  if certbot --nginx -d "$DOMINIO" -d "www.$DOMINIO" --redirect --non-interactive --agree-tos "${extra[@]}"; then
    sleep 2
    echo "Conferindo os outros sites depois do Certbot:"
    if ! conferir_vizinhos; then
      BACKUP=$BACKUP_HTTP; desfazer
      falhar "algum site piorou após o Certbot; voltei ao estado com brunyou.com só em HTTP."
    fi
    echo "HTTPS ativo: https://$DOMINIO"
  else
    echo "Certbot não concluiu (nada foi quebrado). Depois rode: certbot --nginx -d $DOMINIO -d www.$DOMINIO --redirect"
  fi
else
  echo "Pendente. Quando o DNS apontar para $ip_publico, rode:"
  echo "  certbot --nginx -d $DOMINIO -d www.$DOMINIO --redirect"
fi

echo
echo "Pronto. Backup de /etc/nginx em: $BACKUP"
echo "Para desfazer manualmente: sudo rm $ATIVO $DISPONIVEL && sudo nginx -t && sudo systemctl reload nginx"
