#!/usr/bin/env bash
# Script de aprovisionamiento para los nodos del cluster MariaDB Galera
set -euo pipefail

NODE_NAME="$1"
NODE_IP="$2"
NODE_ROLE="$3" # "bootstrap" para el primer nodo, "join" para los nodos 2 y 3

ENV_FILE="/vagrant/.env"
[ -f "$ENV_FILE" ] || ENV_FILE="/vagrant/.env.example"
source <(sed 's/\r$//' "$ENV_FILE")

export DEBIAN_FRONTEND=noninteractive

# 1. Instalar MariaDB, Galera y rsync (para SST)
apt-get update -y
apt-get install -y mariadb-server galera-4 rsync

# 2. Escribir configuracion de Galera (escucha solo en la IP interna)
cat <<EOF > /etc/mysql/mariadb.conf.d/60-galera.cnf
[mysqld]
binlog_format=ROW
default-storage-engine=innodb
innodb_autoinc_lock_mode=2
bind-address=${NODE_IP}

wsrep_on=ON
wsrep_provider=/usr/lib/galera/libgalera_smm.so
wsrep_cluster_name="${GALERA_CLUSTER_NAME}"
wsrep_cluster_address="gcomm://${IP_DB1},${IP_DB2},${IP_DB3}"
wsrep_sst_method=rsync
wsrep_node_address="${NODE_IP}"
wsrep_node_name="${NODE_NAME}"
EOF

# 3. Arrancar o unir el nodo de forma idempotente
WSREP_READY=$(mariadb -Nse "SHOW STATUS LIKE 'wsrep_ready';" 2>/dev/null | awk '{print $2}' || echo "OFF")

if [ "$WSREP_READY" != "ON" ]; then
  if [ "$NODE_ROLE" = "bootstrap" ]; then
    systemctl stop mariadb || true
    galera_new_cluster
  else
    systemctl restart mariadb
  fi
fi

# Esperar a que el nodo este listo en el cluster
for i in {1..30}; do
  READY=$(mariadb -Nse "SHOW STATUS LIKE 'wsrep_ready';" 2>/dev/null | awk '{print $2}' || echo "OFF")
  [ "$READY" = "ON" ] && break
  sleep 2
done

# 4. Crear BD y usuarios solo desde el nodo bootstrap (se replica al resto)
# El usuario de WordPress solo puede conectarse desde la IP de HAProxy
if [ "$NODE_ROLE" = "bootstrap" ]; then
  mariadb <<EOF
CREATE DATABASE IF NOT EXISTS \`${WP_DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${WP_DB_USER}'@'${IP_HAPROXY}' IDENTIFIED BY '${WP_DB_PASS}';
ALTER USER '${WP_DB_USER}'@'${IP_HAPROXY}' IDENTIFIED BY '${WP_DB_PASS}';
GRANT ALL PRIVILEGES ON \`${WP_DB_NAME}\`.* TO '${WP_DB_USER}'@'${IP_HAPROXY}';

CREATE USER IF NOT EXISTS '${HAPROXY_CHECK_USER}'@'${IP_HAPROXY}';
FLUSH PRIVILEGES;
EOF
fi

systemctl enable mariadb
echo "[OK] Nodo Galera ${NODE_NAME} (${NODE_IP}) configurado."