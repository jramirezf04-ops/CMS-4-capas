# Despliegue de WordPress en Arquitectura de 4 Capas con Alta Disponibilidad

## Índice

1. [Introducción y arquitectura del sistema](#1-introducción-y-arquitectura-del-sistema)
   - [Esquema de red y capas](#esquema-de-red-y-capas)
   - [Inventario y direccionamiento IP](#inventario-y-direccionamiento-ip)
2. [Estructura del proyecto y despliegue](#2-estructura-del-proyecto-y-despliegue)
   - [Requisitos previos y variables de entorno](#requisitos-previos-y-variables-de-entorno)
   - [Orden de aprovisionamiento y puesta en marcha](#orden-de-aprovisionamiento-y-puesta-en-marcha)
3. [Instalación y configuración paso a paso](#3-instalación-y-configuración-paso-a-paso)
   - [3.1. Capa 4: Clúster MariaDB Galera](#31-capa-4-clúster-mariadb-galera)
   - [3.2. Capa 3: Balanceador de base de datos HAProxy](#32-capa-3-balanceador-de-base-de-datos-haproxy)
   - [3.3. Capa 2 (BackEnd): Servidor NFS y PHP-FPM](#33-capa-2-backend-servidor-nfs-y-php-fpm)
   - [3.4. Capa 2 (BackEnd): Servidores web Nginx](#34-capa-2-backend-servidores-web-nginx)
   - [3.5. Capa 1 (FrontEnd): Balanceador HTTP Nginx](#35-capa-1-frontend-balanceador-http-nginx)
4. [Verificaciones técnicas y pruebas de alta disponibilidad](#4-verificaciones-técnicas-y-pruebas-de-alta-disponibilidad)
   - [4.1. Clúster Galera y balanceo en HAProxy](#41-clúster-galera-y-balanceo-en-haproxy)
   - [4.2. Almacenamiento compartido NFS y PHP-FPM remoto](#42-almacenamiento-compartido-nfs-y-php-fpm-remoto)
   - [4.3. Balanceo de carga HTTP](#43-balanceo-de-carga-http)
   - [4.4. Tolerancia a fallos en capa web](#44-tolerancia-a-fallos-en-capa-web)
   - [4.5. Tolerancia a fallos en capa de datos](#45-tolerancia-a-fallos-en-capa-de-datos)
5. [Rearranque del clúster Galera tras un apagado total](#5-rearranque-del-clúster-galera-tras-un-apagado-total)
6. [Problemas encontrados y soluciones aplicadas](#6-problemas-encontrados-y-soluciones-aplicadas)
7. [Screencast de demostración](#7-screencast-de-demostración)
8. [Bibliografía y uso de herramientas de IA](#8-bibliografía-y-uso-de-herramientas-de-ia)


## 1. Introducción y arquitectura del sistema

Este proyecto implementa el despliegue automatizado del CMS **WordPress** sobre una infraestructura de **alta disponibilidad en 4 capas** basada en una pila **LEMP** (Linux, Nginx, MariaDB y PHP-FPM). Todo el entorno se aprovisiona mediante **Infraestructura como Código (IaC)** con **Vagrant**, **VirtualBox** y scripts de **Bash** idempotentes sobre máquinas virtuales **Debian 12 (`debian/bookworm64`)**.

El aislamiento de red garantiza que únicamente el balanceador de entrada sea accesible desde el equipo anfitrión mediante redirección de puertos (`localhost:8080 → 80`). Las capas 2, 3 y 4 operan exclusivamente en una red interna aislada (`192.168.50.0/24`) sin exposición directa al exterior.

### Esquema de red y capas

```text
                        [ Cliente / Navegador ]
                                   │
                         http://localhost:8080
                                   ▼
                 ┌───────────────────────────────────┐
                 │  CAPA 1: Balanceador HTTP (Nginx) │
                 │         balanceadorJavier         │
                 │       NAT (:8080->80) + intnet    │
                 └─────────────────┬─────────────────┘
                                   │ (Round-Robin)
                     ┌─────────────┴─────────────┐
                     ▼                           ▼
      ┌──────────────────────────┐ ┌──────────────────────────┐
      │ CAPA 2: Servidor Web 1   │ │ CAPA 2: Servidor Web 2   │
      │ serverweb1Javier (.50.11)│ │ serverweb2Javier (.50.12)│
      │   Nginx + Cliente NFS    │ │   Nginx + Cliente NFS    │
      └─────────────┬────────────┘ └────────────┬─────────────┘
                    └─────────────┬─────────────┘
                                  │ NFS (/var/www/wordpress) + FastCGI (:9000)
                                  ▼
                 ┌───────────────────────────────────┐
                 │ CAPA 2: Almacenamiento y PHP-FPM  │
                 │     serverNFSJavier (.50.15)      │
                 │   NFS Server + PHP-FPM 8.2        │
                 └─────────────────┬─────────────────┘
                                   │ TCP :3306
                                   ▼
                 ┌───────────────────────────────────┐
                 │ CAPA 3: Balanceador BBDD (HAProxy)│
                 │     proxyBBDDJavier (.50.20)      │
                 └─────────────────┬─────────────────┘
                                   │ (Round-Robin + Health Check)
           ┌───────────────────────┼───────────────────────┐
           ▼                       ▼                       ▼
┌─────────────────────┐ ┌─────────────────────┐ ┌─────────────────────┐
│ CAPA 4: Galera N1   │ │ CAPA 4: Galera N2   │ │ CAPA 4: Galera N3   │
│ serverdatosJavier   │ │ serverdatos2Javier  │ │ serverdatos3Javier  │
│  (.50.31) MariaDB   │ │  (.50.32) MariaDB   │ │  (.50.33) MariaDB   │
└─────────────────────┘ └─────────────────────┘ └─────────────────────┘
          ◄──────────── Replicación síncrona Galera ────────────►
```

### Inventario y direccionamiento IP

| Capa | Hostname | IP Interna (`eth1`) | RAM | Rol y servicios principales |
| :--- | :--- | :--- | :--- | :--- |
| **Capa 1 (FrontEnd)** | `balanceadorJavier` | `192.168.50.10` + NAT (`8080→80`) | 512 MB | Proxy inverso y balanceador HTTP (**Nginx**) |
| **Capa 2 (BackEnd)** | `serverweb1Javier` | `192.168.50.11` | 512 MB | **Nginx** + cliente NFS + cabecera `X-Served-By` |
| **Capa 2 (BackEnd)** | `serverweb2Javier` | `192.168.50.12` | 512 MB | **Nginx** + cliente NFS + cabecera `X-Served-By` |
| **Capa 2 (BackEnd)** | `serverNFSJavier` | `192.168.50.15` | 512 MB | Servidor **NFS** (`/var/www/wordpress`), **PHP-FPM 8.2** (`:9000`) y **WP-CLI** |
| **Capa 3 (Proxy BBDD)** | `proxyBBDDJavier` | `192.168.50.20` | 512 MB | **HAProxy** en modo TCP (`:3306`) con comprobación de estado |
| **Capa 4 (Datos)** | `serverdatosJavier` | `192.168.50.31` | 1024 MB | **MariaDB 10.11 + Galera Cluster** (nodo *bootstrap*) |
| **Capa 4 (Datos)** | `serverdatos2Javier` | `192.168.50.32` | 1024 MB | **MariaDB 10.11 + Galera Cluster** |
| **Capa 4 (Datos)** | `serverdatos3Javier` | `192.168.50.33` | 1024 MB | **MariaDB 10.11 + Galera Cluster** |

---

## 2. Estructura del proyecto y despliegue

```text
CMS-4-capas/
├── Vagrantfile               # Definición de las 8 VMs, red interna y orden de arranque
├── .env.example              # Plantilla de variables de entorno sin credenciales reales
├── README.md                 # Documentación técnica del proyecto
├── images/                   # Capturas de pantalla de verificación
└── provision/
    ├── galera.sh             # Instalación y configuración de nodos MariaDB Galera
    ├── haproxy.sh            # Instalación y configuración de HAProxy TCP
    ├── nfs_php.sh            # Servidor NFS, PHP-FPM remoto y despliegue de WordPress
    ├── web.sh                # Servidores web Nginx y montaje NFS (compartido por web1 y web2)
    └── balanceador.sh        # Balanceador HTTP Nginx expuesto al equipo anfitrión
```

### Requisitos previos y variables de entorno
* **VirtualBox** y **Vagrant** instalados en el equipo anfitrión (con al menos ~6 GB de RAM libres).
* Copiar `.env.example` a `.env` en la raíz del proyecto y definir las contraseñas deseadas antes de desplegar:

```powershell
Copy-Item .env.example .env
```

### Orden de aprovisionamiento y puesta en marcha
El `Vagrantfile` define las máquinas en el orden exacto de dependencias para que el despliegue sea completamente desatendido con un solo comando:

1. **Capa 4 (`serverdatosJavier` → `serverdatos2Javier` → `serverdatos3Javier`):** se levanta primero el nodo *bootstrap* y se unen los otros dos nodos.
2. **Capa 3 (`proxyBBDDJavier`):** se configura HAProxy apuntando a los tres nodos Galera ya activos.
3. **Capa 2 (`serverNFSJavier`):** se exporta `/var/www/wordpress`, se configura PHP-FPM y se instala WordPress contra HAProxy.
4. **Capa 2 (`serverweb1Javier`, `serverweb2Javier`):** montan el recurso NFS y configuran Nginx apuntando al PHP-FPM remoto.
5. **Capa 1 (`balanceadorJavier`):** expone el puerto `8080` y balancea las peticiones hacia los dos servidores web.

```powershell
vagrant up
```

Comprobación del estado de las 8 máquinas y del mapeo de puertos (solo el balanceador expone puerto al anfitrión):

```powershell
vagrant status
vagrant port balanceadorJavier
```

![Estado de las VMs y puertos](images/vagrant-status-puertos.png)

Una vez finalizado el aprovisionamiento, WordPress está accesible en **`http://localhost:8080`**:

![Portada de WordPress](images/portada-wordpress.png)

---

## 3. Instalación y configuración paso a paso

Todos los scripts de `provision/` están diseñados para ser **idempotentes**, de modo que ejecutar `vagrant provision` de nuevo reescribe limpiamente los ficheros de configuración sin duplicar líneas.

### 3.1. Capa 4: Clúster MariaDB Galera (`provision/galera.sh`)
* Se instalan `mariadb-server` y `galera-4`.
* Cada nodo se configura en `/etc/mysql/mariadb.conf.d/60-galera.cnf` para escuchar únicamente en su IP de la red interna (`bind-address`) y formar el clúster síncrono multi-maestro:

```ini
[mysqld]
bind-address = 192.168.50.31   # IP interna de cada nodo (.31, .32 o .33)
default_storage_engine = InnoDB
binlog_format = ROW
wsrep_on = ON
wsrep_provider = /usr/lib/galera/libgalera_smm.so
wsrep_cluster_name = "galera_wp"
wsrep_cluster_address = "gcomm://192.168.50.31,192.168.50.32,192.168.50.33"
wsrep_node_address = "192.168.50.31"
```

* El nodo 1 inicializa el clúster con `galera_new_cluster` y los nodos 2 y 3 se incorporan iniciando `mariadb`.
* **Restricción de acceso:** el usuario de WordPress se crea restringido exclusivamente a la IP de HAProxy (`'wp_user'@'192.168.50.20'`), impidiendo conexiones directas desde cualquier otra máquina de la red interna. También se crea un usuario sin privilegios para los *health checks* de HAProxy.

### 3.2. Capa 3: Balanceador de base de datos HAProxy (`provision/haproxy.sh`)
* Se instala `haproxy` y se configura en `/etc/haproxy/haproxy.cfg` un *listener* en modo **TCP** en `192.168.50.20:3306` con balanceo `roundrobin` y comprobación de estado `option mysql-check`:

```haproxy
listen mariadb_galera
    bind 192.168.50.20:3306
    mode tcp
    balance roundrobin
    option mysql-check user haproxy_check
    server serverdatosJavier  192.168.50.31:3306 check inter 2s fall 3 rise 2
    server serverdatos2Javier 192.168.50.32:3306 check inter 2s fall 3 rise 2
    server serverdatos3Javier 192.168.50.33:3306 check inter 2s fall 3 rise 2
```

* Si un nodo de Galera cae, HAProxy lo marca automáticamente como `DOWN` y reparte las conexiones únicamente entre los nodos sanos.

### 3.3. Capa 2 (BackEnd): Servidor NFS y PHP-FPM (`provision/nfs_php.sh`)
* **Servidor NFS:** se instala `nfs-kernel-server` y se exporta `/var/www/wordpress` en `/etc/exports` únicamente a los dos servidores web, aplicando `root_squash` para evitar escalada de privilegios desde los clientes:

```text
/var/www/wordpress 192.168.50.11(rw,sync,no_subtree_check,root_squash) 192.168.50.12(rw,sync,no_subtree_check,root_squash)
```

* **PHP-FPM remoto:** se instalan `php8.2-fpm` y las extensiones necesarias para WordPress (`php8.2-mysql`, `php8.2-curl`, `php8.2-gd`, `php8.2-mbstring`, `php8.2-xml`, `php8.2-zip`). En `/etc/php/8.2/fpm/pool.d/www.conf` se configura la escucha por socket TCP restringida a los servidores web:

```ini
listen = 192.168.50.15:9000
listen.allowed_clients = 192.168.50.11,192.168.50.12
```

* **WordPress y WP-CLI:** se descarga WordPress en `/var/www/wordpress` (propiedad de `www-data:www-data`), se genera `wp-config.php` apuntando a `DB_HOST = 192.168.50.20` (HAProxy) y preparado para operar tras proxy inverso, y se realiza la instalación y personalización inicial mediante `wp-cli`.

### 3.4. Capa 2 (BackEnd): Servidores web Nginx (`provision/web.sh`)
* Se instalan `nfs-common` y `nginx` (el mismo script aprovisiona `serverweb1Javier` y `serverweb2Javier`).
* **Montaje NFS persistente:** se añade la entrada correspondiente en `/etc/fstab` con `_netdev` para montar `192.168.50.15:/var/www/wordpress` en `/var/www/wordpress` automáticamente al arrancar.
* **Configuración de Nginx:**
  * Envía el procesamiento de ficheros `.php` al motor remoto `fastcgi_pass 192.168.50.15:9000;` e incluye explícitamente `fastcgi_param HTTP_HOST $http_host;` para conservar el puerto `:8080`.
  * Añade la cabecera personalizada `add_header X-Served-By $hostname always;` en cada respuesta para identificar qué servidor web atendió la petición.
  * Configura `set_real_ip_from 192.168.50.10;` y `real_ip_header X-Forwarded-For;` para registrar en los logs la IP real del visitante y no la del balanceador.

### 3.5. Capa 1 (FrontEnd): Balanceador HTTP Nginx (`provision/balanceador.sh`)
* Se instala `nginx` y se define un bloque `upstream` con ambos servidores web (`192.168.50.11` y `192.168.50.12`) con detección de fallos (`max_fails` y `fail_timeout`).
* Se reenvían las cabeceras necesarias (`Host $http_host`, `X-Real-IP`, `X-Forwarded-For`, `X-Forwarded-Proto`) hacia los backends.
* Se configura un `log_format` personalizado en `/var/log/nginx/access.log` que incluye la variable `$upstream_addr` para auditar a qué servidor web se envió cada petición.

---

## 4. Verificaciones técnicas y pruebas de alta disponibilidad

### 4.1. Clúster Galera y balanceo en HAProxy
Se comprueba que los tres nodos están sincronizados (`wsrep_cluster_size = 3`, `Primary`, `Synced`) y que las consultas lanzadas desde `serverNFSJavier` hacia HAProxy (`192.168.50.20`) rotan en *round-robin* por los tres nodos:

```powershell
vagrant ssh serverdatosJavier -c "sudo mariadb -e 'SHOW STATUS' | grep -E 'wsrep_cluster_size|wsrep_cluster_status|wsrep_local_state_comment|wsrep_incoming_addresses'"
vagrant ssh serverNFSJavier -c "for i in 1 2 3 4 5 6; do sudo -u www-data wp --path=/var/www/wordpress db query 'SELECT @@hostname;' --skip-column-names; done"
```

![Clúster Galera y balanceo HAProxy](images/galera-haproxy.png)

### 4.2. Almacenamiento compartido NFS y PHP-FPM remoto
Se verifica que ambos servidores web tienen montado el recurso `192.168.50.15:/var/www/wordpress` y que `php-fpm8.2` escucha en el puerto TCP `9000`:

```powershell
vagrant ssh serverweb1Javier -c "df -h /var/www/wordpress"
vagrant ssh serverweb2Javier -c "df -h /var/www/wordpress"
vagrant ssh serverNFSJavier -c "sudo ss -tlnp | grep 9000"
```

![Montaje NFS y PHP-FPM remoto](images/nfs-phpfpm.png)

### 4.3. Balanceo de carga HTTP
Lanzando 6 peticiones consecutivas al balanceador, todas devuelven `HTTP/1.1 200 OK` alternando de forma equilibrada entre `serverweb1Javier` y `serverweb2Javier` según la cabecera `X-Served-By`:

```powershell
1..6 | ForEach-Object { curl.exe -sI http://localhost:8080/ | Select-String "HTTP/|X-Served-By" }
```

![Balanceo HTTP round-robin](images/balanceo-http.png)

### 4.4. Tolerancia a fallos en capa web
Al detener Nginx en `serverweb1Javier`, el balanceador redirige automáticamente todas las peticiones a `serverweb2Javier` sin pérdida de servicio (`HTTP/1.1 200 OK`):

```powershell
vagrant ssh serverweb1Javier -c "sudo systemctl stop nginx"
1..4 | ForEach-Object { curl.exe -sI http://localhost:8080/ | Select-String "HTTP/|X-Served-By" }
vagrant ssh serverweb1Javier -c "sudo systemctl start nginx"
```

![Prueba de caída en capa web](images/ha-caida-web.png)

### 4.5. Tolerancia a fallos en capa de datos
Al detener MariaDB en `serverdatos3Javier`, el clúster conserva el quórum (`wsrep_cluster_size = 2`, `Primary`, `Synced`), HAProxy deja de enviarle consultas y WordPress sigue operativo. Al arrancar el nodo de nuevo, se reincorpora y resincroniza automáticamente (`wsrep_cluster_size = 3`):

```powershell
vagrant ssh serverdatos3Javier -c "sudo systemctl stop mariadb"
vagrant ssh serverdatosJavier -c "sudo mariadb -e 'SHOW STATUS' | grep -E 'wsrep_cluster_size|wsrep_cluster_status|wsrep_local_state_comment'"
vagrant ssh serverNFSJavier -c "for i in 1 2 3 4; do sudo -u www-data wp --path=/var/www/wordpress db query 'SELECT @@hostname;' --skip-column-names; done"
curl.exe -sI http://localhost:8080/ | Select-String "HTTP/|X-Served-By"
vagrant ssh serverdatos3Javier -c "sudo systemctl start mariadb"
vagrant ssh serverdatosJavier -c "sudo mariadb -e 'SHOW STATUS' | grep -E 'wsrep_cluster_size|wsrep_cluster_status|wsrep_local_state_comment'"
```

![Prueba de caída y recuperación en Galera](images/ha-caida-bbdd.png)

---

## 5. Rearranque del clúster Galera tras un apagado total

Si se apagan todas las máquinas virtuales (`vagrant halt`), Galera no inicia automáticamente un clúster nuevo para prevenir situaciones de *split-brain*. Tras volver a encender las máquinas (`vagrant up`), el procedimiento seguro para levantar el clúster consiste en identificar el nodo más actualizado (revisando `/var/lib/mysql/grastate.dat`) y ejecutar el *bootstrap* en él:

```powershell
# 1. Asegurar que MariaDB está detenido en los tres nodos
vagrant ssh serverdatos3Javier -c "sudo systemctl stop mariadb"
vagrant ssh serverdatos2Javier -c "sudo systemctl stop mariadb"
vagrant ssh serverdatosJavier  -c "sudo systemctl stop mariadb"

# 2. Habilitar el bootstrap en el nodo primario e iniciar el clúster
vagrant ssh serverdatosJavier -c "sudo sed -i 's/safe_to_bootstrap: 0/safe_to_bootstrap: 1/' /var/lib/mysql/grastate.dat && sudo galera_new_cluster"

# 3. Incorporar los nodos restantes
vagrant ssh serverdatos2Javier -c "sudo systemctl start mariadb"
vagrant ssh serverdatos3Javier -c "sudo systemctl start mariadb"

# 4. Verificar que los tres nodos están sincronizados
vagrant ssh serverdatosJavier -c "sudo mariadb -e 'SHOW STATUS' | grep -E 'wsrep_cluster_size|wsrep_cluster_status|wsrep_local_state_comment'"
```

---

## 6. Problemas encontrados y soluciones aplicadas

1. **Bucle de redirecciones (`301 Moved Permanently` / `ERR_TOO_MANY_REDIRECTS`) en WordPress:**
   * **Causa:** En Debian 12 (Bookworm), el archivo `/etc/nginx/fastcgi_params` establece por defecto `fastcgi_param HTTP_HOST $host;` en lugar de `$http_host` como medida de seguridad. Al usar un puerto no estándar (`8080`), `$host` eliminaba el número de puerto antes de pasarlo a PHP-FPM, provocando que WordPress (configurado con `http://localhost:8080`) redirigiera indefinidamente hacia sí mismo.
   * **Solución:** Se añadió explícitamente `fastcgi_param HTTP_HOST $http_host;` después de `include fastcgi_params;` en `provision/web.sh` y se reaplicó la configuración con `vagrant provision serverweb1Javier serverweb2Javier`.

2. **Pérdida de conectividad interna y quórum de Galera tras `vagrant suspend` / `vagrant resume`:**
   * **Causa:** Al suspender y reanudar las máquinas en VirtualBox, algunas interfaces de red interna (`eth1`) quedaron incomunicadas en el switch virtual (100% de pérdida de paquetes) y el clúster Galera perdió el quórum al despertarse los nodos de forma asíncrona, provocando errores `500` (*Error establishing a database connection*) en WordPress.
   * **Solución:** Se reiniciaron limpiamente los tres nodos de datos con `vagrant reload serverdatosJavier serverdatos2Javier serverdatos3Javier` para restablecer la red interna y se reanudó el clúster ejecutando el procedimiento de *bootstrap* con `galera_new_cluster`.

---

## 7. Screencast de demostración

* **Enlace al vídeo:** https://drive.google.com/file/d/1NY31Ve987XxTJEGdkpKZokEMVBiqEAfY/view?usp=sharing

---

## 8. Bibliografía y uso de herramientas de IA

### Documentación técnica consultada
* **Vagrant Documentation:** [https://developer.hashicorp.com/vagrant/docs](https://developer.hashicorp.com/vagrant/docs)
* **Nginx Documentation (HTTP Load Balancing & Real IP Module):** [https://nginx.org/en/docs/](https://nginx.org/en/docs/)
* **MariaDB Knowledge Base (Galera Cluster):** [https://mariadb.com/kb/en/galera-cluster/](https://mariadb.com/kb/en/galera-cluster/)
* **HAProxy Configuration Manual:** [https://docs.haproxy.org/](https://docs.haproxy.org/)
* **WordPress & WP-CLI Documentation:** [https://developer.wordpress.org/](https://developer.wordpress.org/)

### Uso de herramientas de Inteligencia Artificial
* **Herramienta:** Google Gemini.
* **Finalidad:** Apoyo en el diagnóstico y resolución de incidencias durante el despliegue (bucle `301` por `fastcgi_params` en Debian Bookworm y recuperación del quórum de Galera tras `vagrant suspend/resume`), verificación de pruebas de alta disponibilidad y estructuración de la documentación técnica.
* **Fecha de uso:** Diciembre de 2026.
