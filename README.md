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
