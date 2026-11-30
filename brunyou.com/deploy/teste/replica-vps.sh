#!/usr/bin/env bash
# SÓ PARA TESTES (GitHub Actions): recria uma réplica do Nginx da VPS para testar o instalador.
# APAGA a configuração de sites do Nginx da máquina onde roda. NUNCA rode na VPS.
set -e
if [ "${CI:-}" != "true" ] && [ "${REPLICA_OK:-}" != "1" ]; then
  echo "Recusado: este script apaga sites do Nginx. Só roda no CI (CI=true)." >&2; exit 1
fi
rm -f /etc/nginx/sites-enabled/* /etc/nginx/snippets/brunyou-landing.conf
rm -rf /var/www/brunyou.com /etc/nginx/sites-available/{brunyou.com,downloads,agendarium.brunyou.com,dojo,vizinho,zz-outro,velho}
mkdir -p /etc/letsencrypt/live/brunyou.com /etc/letsencrypt/live/agendarium
for d in brunyou.com agendarium; do
  [ -f /etc/letsencrypt/live/$d/privkey.pem ] || openssl req -x509 -newkey rsa:2048 -nodes -days 3 -subj "/CN=$d" \
    -keyout /etc/letsencrypt/live/$d/privkey.pem -out /etc/letsencrypt/live/$d/fullchain.pem 2>/dev/null
done
echo 'ssl_protocols TLSv1.2 TLSv1.3;' > /etc/letsencrypt/options-ssl-nginx.conf
[ -f /etc/letsencrypt/ssl-dhparams.pem ] || openssl dhparam -dsaparam -out /etc/letsencrypt/ssl-dhparams.pem 2048 2>/dev/null
for d in smartbpo-preview smartbpo-preview2 smartbpo-preview/videos smartbpo-preview/images downloads match-it agendarium dojo; do mkdir -p /var/www/$d; echo "$d" > /var/www/$d/index.html; done
echo arquivo > /var/www/downloads/app.apk
cat > /etc/nginx/snippets/match-it.conf <<'EOF'
location ^~ /match-it/ {
    alias /var/www/match-it/;
    try_files $uri /match-it/index.html;
}
EOF
cat > /etc/nginx/sites-available/brunyou.com <<'EOF'
server {
    listen 443 ssl http2;

    server_name brunyou.com www.brunyou.com match-it.brunyou.com;

    # --- Configurações de SSL ---
    ssl_certificate /etc/letsencrypt/live/brunyou.com/fullchain.pem; # managed by Certbot
    ssl_certificate_key /etc/letsencrypt/live/brunyou.com/privkey.pem; # managed by Certbot
    include /etc/letsencrypt/options-ssl-nginx.conf;
    ssl_dhparam /etc/letsencrypt/ssl-dhparams.pem;
        access_log /var/log/nginx/brunyou.com_access.log;
    error_log /var/log/nginx/brunyou.com_error.log;

    # =========================================================
    # BLOCO PARA A RAIZ DO DOMÍNIO - AGORA RETORNA ERRO 404
    # =========================================================
    location = / {
        return 404; # Retorna 'Not Found' para quem acessar a raiz.
    }

    # ============================
    # PREVIEW 1 SMARTBPO (Corrigido)
    # ============================
    location ^~ /smartbpo-preview/ {
        alias /var/www/smartbpo-preview/;
        index index.html;
        # Corrigido: O fallback agora aponta para o index DENTRO do subdiretório.
        try_files $uri /smartbpo-preview/index.html;
        access_log off;
        expires 30d;
        add_header Cache-Control "public";
    }
        # Redireciona vídeos chamados fora do subdiretório
        location ^~ /videos/ {
            alias /var/www/smartbpo-preview/videos/;
            access_log off;
            expires 30d;
            add_header Cache-Control "public";
        }

        # (opcional)
        location ^~ /images/ {
            alias /var/www/smartbpo-preview/images/;
            access_log off;
            expires 30d;
            add_header Cache-Control "public";
        }

    # ============================
    # PREVIEW 2 SMARTBPO (Já estava correto)
    # ============================
    location ^~ /smartbpo-preview2/ {
        alias /var/www/smartbpo-preview2/;
        index index.html;
        try_files $uri /smartbpo-preview2/index.html;
        access_log off;
        expires 30d;
        add_header Cache-Control "public";
    }

    # ================================================
    # MATCH IT - VERSÃO SIMPLIFICADA
    # ================================================

    # REGRA 1 (Opcional, mas recomendado): Garante que "brunyou.com/match-it"
    # seja sempre redirecionado para "brunyou.com/match-it/" para consistência.
    rewrite ^/match-it$ /match-it/ permanent;

        include /etc/nginx/snippets/match-it.conf;
    # ============================
    # DOWNLOADS (se houver)
    # ============================
    location /downloads/ {
        root /var/www;
        try_files $uri =404;
    }
}
EOF
cat > /etc/nginx/sites-available/downloads <<'EOF'
server {
    listen 80;
    # Se você tiver um domínio, substitua 'seu_dominio.com'
    # Senão, pode usar o IP da sua VPS ou simplesmente '_'
    server_name brunyou.com;

    location /downloads/ {
        alias /var/www/downloads/;
        autoindex on; # Opcional: lista todos os arquivos na pasta se nenhum for especificado
    }
}
EOF
cat > /etc/nginx/sites-available/agendarium.brunyou.com <<'EOF'
server { listen 80; server_name agendarium.brunyou.com; return 301 https://$host$request_uri; }
server { listen 443 ssl; server_name agendarium.brunyou.com;
  ssl_certificate /etc/letsencrypt/live/agendarium/fullchain.pem; ssl_certificate_key /etc/letsencrypt/live/agendarium/privkey.pem;
  root /var/www/agendarium; }
EOF
cat > /etc/nginx/sites-available/dojo <<'EOF'
server { listen 80; server_name dojo.brunyou.com; root /var/www/dojo; }
EOF
for s in brunyou.com downloads agendarium.brunyou.com dojo default; do ln -sfn /etc/nginx/sites-available/$s /etc/nginx/sites-enabled/$s; done
nginx -t 2>&1 | tail -1
pgrep -x nginx >/dev/null && nginx -s reload || nginx
sleep 1
