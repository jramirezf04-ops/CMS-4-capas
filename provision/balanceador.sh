#!/usr/bin/env bash
# Script de aprovisionamiento para el balanceador de carga Nginx (Capa 1)
set -euo pipefail

ENV_FILE="/vagrant/.env"
[ -f "$ENV_FILE" ] || ENV_FILE="/vagrant/.env.example"
source <(sed 's/\r$//' "$ENV_FILE")

export DEBIAN_FRONTEND=noninteractive

# 1. Instalar Nginx
apt-get update -y
apt-get install -y nginx

# 2. Formato de log personalizado que registra el servidor backend elegido
cat <<'EOF' > /etc/nginx/conf.d/log_balanceador.conf
log_format balanceador_log '$remote_addr - $remote_user [$time_local] "$request" '
                           '$status $body_bytes_sent "$http_referer" '
                           '"$http_user_agent" -> backend: $upstream_addr';
EOF

# 3. Configurar upstream hacia los dos servidores web y proxy inverso
cat <<EOF > /etc/nginx/sites-available/balanceador
upstream backend_web {
    server ${IP_WEB1}:80 max_fails=2 fail_timeout=10s;
    server ${IP_WEB2}:80 max_fails=2 fail_timeout=10s;
}

server {
    listen 80;
    server_name _;

    client_max_body_size 64M;
    access_log /var/log/nginx/access.log balanceador_log;
    error_log  /var/log/nginx/error.log;

    location / {
        proxy_pass http://backend_web;
        proxy_connect_timeout 2s;
        proxy_set_header Host \$http_host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_next_upstream error timeout invalid_header http_500 http_502 http_503 http_504;
    }
}
EOF

rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/balanceador /etc/nginx/sites-enabled/balanceador

nginx -t
systemctl enable nginx
systemctl restart nginx

echo "[OK] Balanceador de carga Nginx listo en puerto 80 (mapeado a 8080)."