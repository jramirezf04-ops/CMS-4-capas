#!/usr/bin/env bash
# Script de aprovisionamiento para el balanceador de base de datos HAProxy
set -euo pipefail

ENV_FILE="/vagrant/.env"
[ -f "$ENV_FILE" ] || ENV_FILE="/vagrant/.env.example"
source <(sed 's/\r$//' "$ENV_FILE")

export DEBIAN_FRONTEND=noninteractive

# 1. Instalar HAProxy
apt-get update -y
apt-get install -y haproxy

# 2. Configurar HAProxy en modo TCP para el cluster Galera con health-check MySQL
cat <<EOF > /etc/haproxy/haproxy.cfg
global
    log /dev/log local0
    log /dev/log local1 notice
    chroot /var/lib/haproxy
    stats socket /run/haproxy/admin.sock mode 660 level admin
    stats timeout 30s
    user haproxy
    group haproxy
    daemon

defaults
    log     global
    mode    tcp
    option  tcplog
    option  dontlognull
    timeout connect 5s
    timeout client  60s
    timeout server  60s

listen mariadb_galera
    bind ${IP_HAPROXY}:3306
    mode tcp
    balance roundrobin
    option mysql-check user ${HAPROXY_CHECK_USER}
    server serverdatosJavier  ${IP_DB1}:3306 check inter 2s fall 3 rise 2
    server serverdatos2Javier ${IP_DB2}:3306 check inter 2s fall 3 rise 2
    server serverdatos3Javier ${IP_DB3}:3306 check inter 2s fall 3 rise 2
EOF

# 3. Validar y reiniciar servicio
haproxy -c -f /etc/haproxy/haproxy.cfg
systemctl enable haproxy
systemctl restart haproxy

echo "[OK] HAProxy configurado en ${IP_HAPROXY}:3306."