# -*- mode: ruby -*-
# vi: set ft=ruby :

Vagrant.configure("2") do |config|
  config.vm.box = "debian/bookworm64"

  # Bloque comun para poblar /etc/hosts en todas las maquinas (permite ping por nombre)
  hosts_script = <<~SHELL
    cat <<EOF > /etc/hosts
    127.0.0.1       localhost
    192.168.50.10   balanceadorJavier
    192.168.50.11   serverweb1Javier
    192.168.50.12   serverweb2Javier
    192.168.50.15   serverNFSJavier
    192.168.50.20   proxyBBDDJavier
    192.168.50.31   serverdatosJavier
    192.168.50.32   serverdatos2Javier
    192.168.50.33   serverdatos3Javier
    EOF
  SHELL

  # CAPA 4: CLUSTER MARIADB GALERA (3 NODOS)
  [
    { name: "serverdatosJavier",  ip: "192.168.50.31", role: "bootstrap" },
    { name: "serverdatos2Javier", ip: "192.168.50.32", role: "join" },
    { name: "serverdatos3Javier", ip: "192.168.50.33", role: "join" }
  ].each do |node|
    config.vm.define node[:name] do |db|
      db.vm.hostname = node[:name]
      db.vm.network "private_network", ip: node[:ip], virtualbox__intnet: "red_interna_ha"
      db.vm.provider "virtualbox" do |vb|
        vb.name = node[:name]
        vb.memory = 1024
        vb.cpus = 1
      end
      db.vm.provision "shell", inline: hosts_script
      db.vm.provision "shell", path: "provision/galera.sh", args: [node[:name], node[:ip], node[:role]]
    end
  end

  # CAPA 3: BALANCEADOR DE BASE DE DATOS (HAPROXY)
  config.vm.define "proxyBBDDJavier" do |haproxy|
    haproxy.vm.hostname = "proxyBBDDJavier"
    haproxy.vm.network "private_network", ip: "192.168.50.20", virtualbox__intnet: "red_interna_ha"
    haproxy.vm.provider "virtualbox" do |vb|
      vb.name = "proxyBBDDJavier"
      vb.memory = 512
      vb.cpus = 1
    end
    haproxy.vm.provision "shell", inline: hosts_script
    haproxy.vm.provision "shell", path: "provision/haproxy.sh"
  end

  # CAPA 2 (A): SERVIDOR NFS + PHP-FPM + WORDPRESS
  config.vm.define "serverNFSJavier" do |nfs|
    nfs.vm.hostname = "serverNFSJavier"
    nfs.vm.network "private_network", ip: "192.168.50.15", virtualbox__intnet: "red_interna_ha"
    nfs.vm.provider "virtualbox" do |vb|
      vb.name = "serverNFSJavier"
      vb.memory = 512
      vb.cpus = 1
    end
    nfs.vm.provision "shell", inline: hosts_script
    nfs.vm.provision "shell", path: "provision/nfs_php.sh"
  end

  # CAPA 2 (B): SERVIDORES WEB NGINX (2 NODOS)
  [
    { name: "serverweb1Javier", ip: "192.168.50.11" },
    { name: "serverweb2Javier", ip: "192.168.50.12" }
  ].each do |web_node|
    config.vm.define web_node[:name] do |web|
      web.vm.hostname = web_node[:name]
      web.vm.network "private_network", ip: web_node[:ip], virtualbox__intnet: "red_interna_ha"
      web.vm.provider "virtualbox" do |vb|
        vb.name = web_node[:name]
        vb.memory = 512
        vb.cpus = 1
      end
      web.vm.provision "shell", inline: hosts_script
      web.vm.provision "shell", path: "provision/web.sh", args: [web_node[:ip]]
    end
  end

  # CAPA 1: BALANCEADOR DE CARGA NGINX (UNICO EXPUESTO)
  config.vm.define "balanceadorJavier" do |lb|
    lb.vm.hostname = "balanceadorJavier"
    lb.vm.network "private_network", ip: "192.168.50.10", virtualbox__intnet: "red_interna_ha"
    lb.vm.network "forwarded_port", guest: 80, host: 8080
    lb.vm.provider "virtualbox" do |vb|
      vb.name = "balanceadorJavier"
      vb.memory = 512
      vb.cpus = 1
    end
    lb.vm.provision "shell", inline: hosts_script
    lb.vm.provision "shell", path: "provision/balanceador.sh"
  end
end