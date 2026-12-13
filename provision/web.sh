#!/usr/bin/env bash
# Script de aprovisionamiento comun para serverweb1Javier y serverweb2Javier
set -euo pipefail

WEB_IP="$1"

ENV_FILE="/vagrant/.env"
[ -f "$ENV_FILE" ] || ENV_FILE="/vagrant/.env.example"
source <(sed 's/\r$//' "$ENV_FILE")

export DEBIAN_FRONTEND=noninteractive

# 1. Instalar cliente NFS y Nginx
apt-get update -y
apt-get install -y nfs-common nginx

# 2. Configurar montaje NFS persistente en /etc/fstab (idempotente)
WP_PATH="/var/www/wordpress"
mkdir -p "$WP_PATH"

FSTAB_LINE="${IP_NFS}:${WP_PATH} ${WP_PATH} nfs defaults,_netdev 0 0"
if ! grep -Fq "${IP_NFS}:${WP_PATH}" /etc/fstab; then
  echo "$FSTAB_LINE" >> /etc/fstab
fi

mountpoint -q "$WP_PATH" || mount -a

# 3. Configurar Nginx: cabecera con hostname, IP real del cliente y PHP-FPM remoto por TCP
cat <<EOF > /etc/nginx/sites-available/wordpress
server {
    listen ${WEB_IP}:80;
    server_name _;

    root ${WP_PATH};
    index index.php index.html;
    client_max_body_size 64M;

    # Cabecera con el nombre del servidor web que atiende la peticion
    add_header X-Served-By \$hostname always;

    # Registrar la IP real del visitante y no la del balanceador
    set_real_ip_from ${IP_BALANCEADOR};
    real_ip_header X-Forwarded-For;
    real_ip_recursive on;

    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }

    location ~ \.php\$ {
        try_files \$uri =404;
        include fastcgi_params;
        fastcgi_param HTTP_HOST \$http_host;
        fastcgi_pass ${IP_NFS}:9000;
        fastcgi_index index.php;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
    }

    location ~ /\.ht {
        deny all;
    }
}
EOF

rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/wordpress /etc/nginx/sites-enabled/wordpress

nginx -t
systemctl enable nginx
systemctl restart nginx

echo "[OK] Servidor web $(hostname) (${WEB_IP}) listo."