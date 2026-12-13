# CMS-4-capas

# Despliegue de WordPress en Arquitectura de 4 Capas con Alta Disponibilidad

Proyecto de infraestructura como código (IaC) con **Vagrant** y **VirtualBox** sobre **Debian 12 (Bookworm)** que despliega un CMS **WordPress** distribuido en **4 capas desacopladas** y **8 máquinas virtuales**, con balanceo de carga en capa web y base de datos, almacenamiento compartido por NFS, ejecución remota de PHP-FPM y replicación síncrona multi-maestro mediante **MariaDB Galera Cluster**.


## 1. Arquitectura del sistema

```text
                        [ Cliente / Navegador ]
                                   │
                         http://localhost:8080
                                   ▼
                 ┌───────────────────────────────────┐
                 │  Capa 1: Balanceador HTTP (Nginx) │
                 │         balanceadorJavier         │
                 └─────────────────┬─────────────────┘
                                   │ (Round-Robin)
                     ┌─────────────┴─────────────┐
                     ▼                           ▼
      ┌──────────────────────────┐ ┌──────────────────────────┐
      │ Capa 2: Servidor Web 1   │ │ Capa 2: Servidor Web 2   │
      │ serverweb1Javier (.50.11)│ │ serverweb2Javier (.50.12)│
      │   Nginx + Cliente NFS    │ │   Nginx + Cliente NFS    │
      └─────────────┬────────────┘ └────────────┬─────────────┘
                    └─────────────┬─────────────┘
                                  │ NFS (/var/www/wordpress) + FastCGI (:9000)
                                  ▼
                 ┌───────────────────────────────────┐
                 │ Capa 3: Almacenamiento y PHP-FPM  │
                 │     serverNFSJavier (.50.15)      │
                 │   NFS Server + PHP-FPM 8.2        │
                 └─────────────────┬─────────────────┘
                                   │ TCP :3306
                                   ▼
                 ┌───────────────────────────────────┐
                 │  Balanceador BBDD (HAProxy TCP)   │
                 │     proxyBBDDJavier (.50.20)      │
                 └─────────────────┬─────────────────┘
                                   │ (Round-Robin)
           ┌───────────────────────┼───────────────────────┐
           ▼                       ▼                       ▼
┌─────────────────────┐ ┌─────────────────────┐ ┌─────────────────────┐
│ Capa 4: Galera N1   │ │ Capa 4: Galera N2   │ │ Capa 4: Galera N3   │
│ serverdatosJavier   │ │ serverdatos2Javier  │ │ serverdatos3Javier  │
│  (.50.31) MariaDB   │ │  (.50.32) MariaDB   │ │  (.50.33) MariaDB   │
└─────────────────────┘ └─────────────────────┘ └─────────────────────┘
          ◄──────────── Replicación síncrona Galera ────────────►
```

### Inventario de máquinas virtuales

| Capa | Hostname | IP Interna | Rol y servicios principales |
| :--- | :--- | :--- | :--- |
| **1. Balanceo Web** | `balanceadorJavier` | Red interna + NAT (`8080 → 80`) | Proxy inverso y balanceador HTTP con **Nginx** |
| **2. Servidores Web** | `serverweb1Javier` | `192.168.50.11` | **Nginx** + montaje NFS cliente + cabecera `X-Served-By` |
| **2. Servidores Web** | `serverweb2Javier` | `192.168.50.12` | **Nginx** + montaje NFS cliente + cabecera `X-Served-By` |
| **3. Datos y PHP** | `serverNFSJavier` | `192.168.50.15` | Servidor **NFS** (`/var/www/wordpress`), **PHP-FPM 8.2** (`:9000`) y **WP-CLI** |
| **4. Balanceo BBDD** | `proxyBBDDJavier` | `192.168.50.20` | **HAProxy** en modo TCP (`:3306`) con *health checks* a Galera |
| **4. Base de Datos** | `serverdatosJavier` | `192.168.50.31` | **MariaDB 10.11 + Galera Cluster** (nodo *bootstrap*) |
| **4. Base de Datos** | `serverdatos2Javier` | `192.168.50.32` | **MariaDB 10.11 + Galera Cluster** |
| **4. Base de Datos** | `serverdatos3Javier` | `192.168.50.33` | **MariaDB 10.11 + Galera Cluster** |


## 2. Despliegue del entorno

### Requisitos previos
* **VirtualBox** y **Vagrant** instalados en el equipo anfitrión.
* Archivo `.env` en la raíz del proyecto con las credenciales de base de datos y WordPress.

### Puesta en marcha
Desde la raíz del proyecto (`CMS-4-capas`), levantar toda la infraestructura en orden con:

```powershell
vagrant up
```

Una vez finalizado el aprovisionamiento, se comprueba el estado de las 8 máquinas y el reenvío de puertos del balanceador:

```powershell
vagrant status
vagrant port balanceadorJavier
```

![Estado de las VMs y puertos](images/vagrant-status-puertos.png)

La aplicación queda accesible desde el equipo anfitrión en **`http://localhost:8080`**.

![Portada de WordPress](images/portada-wordpress.png)

## 3. Verificaciones técnicas

### 3.1. Clúster MariaDB Galera y balanceo en HAProxy
Se comprueba que los tres nodos de base de datos forman un clúster primario sincronizado (`wsrep_cluster_size = 3`, `Primary`, `Synced`) y que las consultas lanzadas desde WordPress hacia HAProxy (`192.168.50.20`) se reparten en *round-robin* entre los tres nodos:

```powershell
vagrant ssh serverdatosJavier -c "sudo mariadb -e 'SHOW STATUS' | grep -E 'wsrep_cluster_size|wsrep_cluster_status|wsrep_local_state_comment|wsrep_incoming_addresses'"
vagrant ssh serverNFSJavier -c "for i in 1 2 3 4 5 6; do sudo -u www-data wp --path=/var/www/wordpress db query 'SELECT @@hostname;' --skip-column-names; done"
```

![Clúster Galera y balanceo HAProxy](images/galera-haproxy.png)

### 3.2. Almacenamiento compartido NFS y PHP-FPM remoto
Se verifica que ambos servidores web tienen montado el recurso NFS `192.168.50.15:/var/www/wordpress` y que el proceso `php-fpm8.2` escucha peticiones FastCGI en `192.168.50.15:9000`:

```powershell
vagrant ssh serverweb1Javier -c "df -h /var/www/wordpress"
vagrant ssh serverweb2Javier -c "df -h /var/www/wordpress"
vagrant ssh serverNFSJavier -c "sudo ss -tlnp | grep 9000"
```

![Montaje NFS y PHP-FPM remoto](images/nfs-phpfpm.png)

### 3.3. Balanceo de carga HTTP en capa web
Lanzando 6 peticiones consecutivas al balanceador, todas devuelven `HTTP/1.1 200 OK` alternando de forma equilibrada entre `serverweb1Javier` y `serverweb2Javier` según la cabecera `X-Served-By`:

```powershell
1..6 | ForEach-Object { curl.exe -sI http://localhost:8080/ | Select-String "HTTP/|X-Served-By" }
```

![Balanceo HTTP round-robin](images/balanceo-http.png)


## 4. Pruebas de alta disponibilidad (tolerancia a fallos)

### 4.1. Caída de un servidor web
Se detiene el servicio `nginx` en `serverweb1Javier` y se realizan peticiones a `http://localhost:8080/`. El balanceador detecta el fallo de forma transparente y dirige todo el tráfico a `serverweb2Javier` manteniendo respuestas `200 OK`:

```powershell
vagrant ssh serverweb1Javier -c "sudo systemctl stop nginx"
1..4 | ForEach-Object { curl.exe -sI http://localhost:8080/ | Select-String "HTTP/|X-Served-By" }
vagrant ssh serverweb1Javier -c "sudo systemctl start nginx"
```

![Prueba de caída en capa web](images/ha-caida-web.png)

### 4.2. Caída y recuperación automática de un nodo de Galera
Se detiene `mariadb` en `serverdatos3Javier`. El clúster mantiene el quórum (`wsrep_cluster_size = 2`, `Primary`, `Synced`), HAProxy deja de enviar tráfico al nodo caído y WordPress sigue sirviendo `200 OK`. Al arrancar de nuevo el servicio, el nodo 3 se reincorpora y resincroniza automáticamente (`wsrep_cluster_size = 3`):

```powershell
vagrant ssh serverdatos3Javier -c "sudo systemctl stop mariadb"
vagrant ssh serverdatosJavier -c "sudo mariadb -e 'SHOW STATUS' | grep -E 'wsrep_cluster_size|wsrep_cluster_status|wsrep_local_state_comment'"
vagrant ssh serverNFSJavier -c "for i in 1 2 3 4; do sudo -u www-data wp --path=/var/www/wordpress db query 'SELECT @@hostname;' --skip-column-names; done"
curl.exe -sI http://localhost:8080/ | Select-String "HTTP/|X-Served-By"
vagrant ssh serverdatos3Javier -c "sudo systemctl start mariadb"
vagrant ssh serverdatosJavier -c "sudo mariadb -e 'SHOW STATUS' | grep -E 'wsrep_cluster_size|wsrep_cluster_status|wsrep_local_state_comment'"
```

![Prueba de caída y recuperación en Galera](images/ha-caida-bbdd.png)


## 5. Rearranque del clúster Galera tras un apagado total

Si se apagan todas las máquinas virtuales (`vagrant halt`), Galera no arranca automáticamente un clúster nuevo para evitar *split-brain*. Para levantarlo de forma segura tras encender las VMs:

```powershell
# 1. Asegurar que MariaDB está detenido en los 3 nodos
vagrant ssh serverdatos3Javier -c "sudo systemctl stop mariadb"
vagrant ssh serverdatos2Javier -c "sudo systemctl stop mariadb"
vagrant ssh serverdatosJavier  -c "sudo systemctl stop mariadb"

# 2. Habilitar bootstrap en el nodo más actualizado e iniciar el clúster
vagrant ssh serverdatosJavier -c "sudo sed -i 's/safe_to_bootstrap: 0/safe_to_bootstrap: 1/' /var/lib/mysql/grastate.dat && sudo galera_new_cluster"

# 3. Unir los nodos restantes
vagrant ssh serverdatos2Javier -c "sudo systemctl start mariadb"
vagrant ssh serverdatos3Javier -c "sudo systemctl start mariadb"
```

---

## 6. Problemas encontrados y soluciones aplicadas

1. **Bucle de redirecciones (`301 Moved Permanently` / `ERR_TOO_MANY_REDIRECTS`) en WordPress:**
   * **Causa:** En Debian 12 (Bookworm), el archivo por defecto `/etc/nginx/fastcgi_params` define `fastcgi_param HTTP_HOST $host;` en lugar de `$http_host` por motivos de seguridad. Esto eliminaba el puerto `:8080` al reenviar la petición a PHP-FPM, provocando que WordPress (configurado con `http://localhost:8080`) redirigiera indefinidamente a sí mismo.
   * **Solución:** Se añadió explícitamente `fastcgi_param HTTP_HOST $http_host;` después de `include fastcgi_params;` en `provision/web.sh` y se reaplicó la configuración con `vagrant provision serverweb1Javier serverweb2Javier`.

2. **Pérdida de conectividad interna y quórum de Galera tras `vagrant suspend` / `vagrant resume`:**
   * **Causa:** Al suspender y reanudar las máquinas en VirtualBox, algunas interfaces de red interna (`eth1`) perdieron comunicación con el switch virtual (100% de pérdida de paquetes) y el clúster Galera perdió el quórum al despertarse los nodos de forma asíncrona, generando un error `500` (*Database Error*) en WordPress.
   * **Solución:** Se realizó un reinicio limpio de los nodos de base de datos con `vagrant reload serverdatosJavier serverdatos2Javier serverdatos3Javier` para restaurar la red interna y se reanudó el clúster ejecutando el procedimiento de *bootstrap* con `galera_new_cluster`.
