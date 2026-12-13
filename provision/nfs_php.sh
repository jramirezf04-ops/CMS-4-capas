#!/usr/bin/env bash
# Script de aprovisionamiento para servidor NFS + PHP-FPM + instalacion de WordPress
set -euo pipefail

ENV_FILE="/vagrant/.env"
[ -f "$ENV_FILE" ] || ENV_FILE="/vagrant/.env.example"
source <(sed 's/\r$//' "$ENV_FILE")

export DEBIAN_FRONTEND=noninteractive

# 1. Instalar NFS, PHP 8.2-FPM con extensiones de WordPress y cliente MariaDB
apt-get update -y
apt-get install -y nfs-kernel-server mariadb-client curl less \
  php8.2-fpm php8.2-cli php8.2-mysql php8.2-curl php8.2-gd \
  php8.2-mbstring php8.2-xml php8.2-zip php8.2-intl

# 2. Configurar limites de subida en PHP-FPM
PHP_INI="/etc/php/8.2/fpm/php.ini"
sed -i 's/^upload_max_filesize = .*/upload_max_filesize = 64M/' "$PHP_INI"
sed -i 's/^post_max_size = .*/post_max_size = 64M/' "$PHP_INI"

# 3. Configurar PHP-FPM en socket TCP restringido solo a los dos servidores web
POOL_CONF="/etc/php/8.2/fpm/pool.d/www.conf"
sed -i "s|^listen = .*|listen = ${IP_NFS}:9000|" "$POOL_CONF"
if grep -qE '^;?listen\.allowed_clients' "$POOL_CONF"; then
  sed -i "s|^;\?listen\.allowed_clients = .*|listen.allowed_clients = ${IP_WEB1},${IP_WEB2}|" "$POOL_CONF"
else
  echo "listen.allowed_clients = ${IP_WEB1},${IP_WEB2}" >> "$POOL_CONF"
fi

systemctl enable php8.2-fpm
systemctl restart php8.2-fpm

# 4. Instalar WP-CLI si no existe
if [ ! -f /usr/local/bin/wp ]; then
  curl -sSL https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar -o /usr/local/bin/wp
  chmod +x /usr/local/bin/wp
fi

# 5. Descargar e instalar WordPress conectado a traves de HAProxy
WP_PATH="/var/www/wordpress"
mkdir -p "$WP_PATH"
chown -R www-data:www-data "$WP_PATH"

if [ ! -f "${WP_PATH}/wp-settings.php" ]; then
  sudo -u www-data wp --path="$WP_PATH" core download
fi

if [ ! -f "${WP_PATH}/wp-config.php" ]; then
  sudo -u www-data wp --path="$WP_PATH" config create \
    --dbname="${WP_DB_NAME}" \
    --dbuser="${WP_DB_USER}" \
    --dbpass="${WP_DB_PASS}" \
    --dbhost="${IP_HAPROXY}:3306" \
    --extra-php <<'PHP'
// Ajuste para trabajar detras del balanceador de carga Nginx
if ( isset( $_SERVER['HTTP_X_FORWARDED_PROTO'] ) && $_SERVER['HTTP_X_FORWARDED_PROTO'] === 'https' ) {
    $_SERVER['HTTPS'] = 'on';
}
if ( isset( $_SERVER['HTTP_X_FORWARDED_HOST'] ) ) {
    $_SERVER['HTTP_HOST'] = $_SERVER['HTTP_X_FORWARDED_HOST'];
}
PHP
fi

if ! sudo -u www-data wp --path="$WP_PATH" core is-installed 2>/dev/null; then
  sudo -u www-data wp --path="$WP_PATH" core install \
    --url="${WP_URL}" \
    --title="${WP_TITLE}" \
    --admin_user="${WP_ADMIN_USER}" \
    --admin_password="${WP_ADMIN_PASS}" \
    --admin_email="${WP_ADMIN_EMAIL}" \
    --skip-email

  sudo -u www-data wp --path="$WP_PATH" language core install es_ES --activate
  sudo -u www-data wp --path="$WP_PATH" site switch-language es_ES
  sudo -u www-data wp --path="$WP_PATH" option update timezone_string "Europe/Madrid"
  sudo -u www-data wp --path="$WP_PATH" rewrite structure '/%postname%/' --hard
  sudo -u www-data wp --path="$WP_PATH" theme install "${WP_THEME}" --activate

  sudo -u www-data wp --path="$WP_PATH" post create \
    --post_type=post \
    --post_status=publish \
    --post_title="Despliegue en alta disponibilidad de 4 capas" \
    --post_content="WordPress funcionando sobre Nginx balanceado, almacenamiento NFS, PHP-FPM remoto, HAProxy y cluster MariaDB Galera de 3 nodos."
fi

# 6. Permisos correctos de WordPress
chown -R www-data:www-data "$WP_PATH"
find "$WP_PATH" -type d -exec chmod 755 {} \;
find "$WP_PATH" -type f -exec chmod 644 {} \;
chmod 640 "${WP_PATH}/wp-config.php"

# 7. Exportar /var/www/wordpress por NFS solo a los dos servidores web con root_squash
cat <<EOF > /etc/exports
${WP_PATH} ${IP_WEB1}(rw,sync,no_subtree_check,root_squash) ${IP_WEB2}(rw,sync,no_subtree_check,root_squash)
EOF

exportfs -ra
systemctl enable nfs-kernel-server
systemctl restart nfs-kernel-server

echo "[OK] NFS + PHP-FPM (${IP_NFS}:9000) + WordPress listos."