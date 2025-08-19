# -*- mode: ruby -*-
# vi: set ft=ruby :

VAGRANTFILE_API_VERSION = 2

Vagrant.require_version '>= 2.0.0'

Vagrant.configure(VAGRANTFILE_API_VERSION) do |config|
  config.vm.define "sftp-server" do |srv|
    # Box base (Ubuntu como exemplo)
    srv.vm.box = "bento/ubuntu-22.04"

    # Hostname da VM
    srv.vm.hostname = "sftp-devops.local"

    # Interface de rede (acesso local)
    srv.vm.network "private_network", ip: "192.168.56.50"

    # Recursos da VM
    srv.vm.provider "virtualbox" do |vb|
      vb.name   = "sftp-server"
      vb.memory = 1024
      vb.cpus   = 1
    end

    # Sem provisionamento automático – você fará manual
    # Se quiser, pode habilitar shell inline no futuro
    # srv.vm.provision "shell", inline: <<-SHELL
    #   apt-get update && apt-get install -y openssh-server
    # SHELL
  end
end
