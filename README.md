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


