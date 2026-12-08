# UBI-SPIKE (#163): a hand build of Ubuntu 26.04 LTS on this standalone ESXi host, to learn what the real template
# (UBI-TEMPLATE) needs. Not run by the console, and not validated by Infra CI (which validates images/ only): it lives
# in its own folder so its variables don't clash with debian13.pkr.hcl's. Follow docs/runbooks/ubuntu-spike.md.
#
# It reuses images/'s scripts and hardening role unchanged on purpose: the spike records what breaks under Ubuntu's
# sudo-rs and uutils.

packer {
  required_plugins {
    vsphere = {
      source  = "github.com/hashicorp/vsphere"
      version = ">= 1.4.0, < 2.2.0" # below 2.2.0 for standalone ESXi, as debian13.pkr.hcl
    }
    ansible = {
      source  = "github.com/hashicorp/ansible"
      version = ">= 1.1.0, < 2.0.0"
    }
  }
}

variable "vsphere_server" {
  type      = string
  sensitive = true
}

variable "vsphere_user" {
  type      = string
  sensitive = true
}

variable "vsphere_password" {
  type      = string
  sensitive = true
}

variable "host" {
  type    = string
  default = "rack.hostilecity.local"
}

variable "datastore" {
  type    = string
  default = "datastore1"
}

variable "network" {
  description = "Protected, as the console's builds use: it reaches archive.ubuntu.com and security.ubuntu.com."
  type        = string
  default     = "Protected Network"
}

variable "guest_id" {
  description = "OQ-11: try ubuntu64Guest first; record the error if the host refuses it."
  type        = string
  default     = "ubuntu64Guest"
}

variable "ubuntu_version" {
  description = "The point release on releases.ubuntu.com/26.04/, such as 26.04.1."
  type        = string
  default     = "26.04.1"
}

variable "iso_checksum" {
  description = "The ISO's SHA-256 from releases.ubuntu.com/26.04/SHA256SUMS (verify that file's signature first, as the runbook says)."
  type        = string
}

variable "insecure_connection" {
  description = "Skip the ESXi certificate check, as hand builds of debian13.pkr.hcl do on the LAN; false if the host's certificate is trusted here."
  type        = bool
  default     = true
}

variable "build_password" {
  description = "Temporary password for the build user."
  type        = string
  sensitive   = true
}

variable "run_harden" {
  description = "Run images/roles/harden too. Its failures are expected (UBI-HARDEN fixes them) and stop the build there, after the findings are downloaded."
  type        = bool
  default     = false
}

locals {
  version    = "ubuntu2604-spike"
  root       = abspath(path.root)
  images     = abspath("${path.root}/..")
  output_dir = "${local.root}/output/${local.version}"
  # Packer has bcrypt() only: the spike records whether the installer accepts a $2b$ hash (else use SHA-512 crypt).
  user_data = templatefile("${path.root}/http/user-data.pkrtpl", { build_password_hash = bcrypt(var.build_password) })
}

source "vsphere-iso" "ubuntu2604" {
  vcenter_server      = var.vsphere_server
  username            = var.vsphere_user
  password            = var.vsphere_password
  insecure_connection = var.insecure_connection

  datacenter = "ha-datacenter"
  host       = var.host
  datastore  = var.datastore

  vm_name              = local.version
  guest_os_type        = var.guest_id
  firmware             = "bios"
  CPUs                 = 2
  RAM                  = 4096 # the live installer needs more than Debian's netinst
  disk_controller_type = ["pvscsi"]
  storage {
    disk_size             = 10240
    disk_thin_provisioned = true
  }
  network_adapters {
    network      = var.network
    network_card = "vmxnet3"
  }

  iso_url      = "https://releases.ubuntu.com/26.04/ubuntu-${var.ubuntu_version}-live-server-amd64.iso"
  iso_checksum = "sha256:${var.iso_checksum}"
  remove_cdrom = true

  # One fixed port, so OPNsense needs one rule if protected can't already reach the build machine.
  http_port_min = 8811
  http_port_max = 8811
  http_content = {
    "/autoinstall/user-data" = local.user_data
    "/autoinstall/meta-data" = ""
  }
  # GRUB's console, not menu positions (they differ between point releases). The ';' in ds= needs the quotes.
  boot_wait = "5s"
  boot_command = [
    "c<wait3>",
    "linux /casper/vmlinuz autoinstall 'ds=nocloud;s=http://{{ .HTTPIP }}:{{ .HTTPPort }}/autoinstall/' ---<enter><wait3>",
    "initrd /casper/initrd<enter><wait3>",
    "boot<enter>"
  ]

  # The live installer runs its own SSH server, as user "installer". Packer signs in as "packer", who exists only on the
  # installed system, so it keeps failing (and retrying) until that system boots. Record whether this holds.
  communicator           = "ssh"
  ssh_username           = "packer"
  ssh_password           = var.build_password
  ssh_timeout            = "45m"
  ssh_handshake_attempts = 1000 # every failed sign-in to the installer counts; ssh_timeout decides

  shutdown_command = "echo '${var.build_password}' | sudo -S /sbin/shutdown -P now"

  convert_to_template = false
  destroy             = true
  export {
    name             = local.version
    force            = true
    output_format    = "ovf"
    manifest         = "sha256"
    output_directory = local.output_dir
  }
  notes = "UBI-SPIKE hand build of Ubuntu ${var.ubuntu_version}. op-works images/spike-ubuntu2604."
}

build {
  sources = ["source.vsphere-iso.ubuntu2604"]

  # What the spike records (runbook step 3), first, before base.sh changes anything (it installs systemd-timesyncd,
  # which replaces chrony, and upgrades the kernel). Every command may fail without stopping the build.
  provisioner "shell" {
    execute_command = "echo '${var.build_password}' | sudo -S -E sh -ux '{{ .Path }}'"
    inline = [
      "mkdir -p /tmp/spike",
      "{ ls -la /etc/cloud/cloud.cfg.d/ /etc/netplan/; cat /etc/netplan/*.yaml; ls -la /swap.img; } > /tmp/spike/leftovers.txt 2>&1 || true",
      "cat /etc/apt/sources.list.d/*.sources /etc/apt/sources.list > /tmp/spike/sources.txt 2>&1 || true",
      "apt-cache policy minisign age jq > /tmp/spike/universe.txt 2>&1 || true",
      "dpkg -l 'linux-*' > /tmp/spike/kernel.txt 2>&1 || true",
      "{ ls -la /var/lib/ubuntu-advantage/ /etc/ubuntu-advantage/; pro status --format json; } > /tmp/spike/pro.txt 2>&1 || true",
      "ls -la /etc/needrestart/ /etc/needrestart/conf.d/ > /tmp/spike/needrestart.txt 2>&1 || true",
      "{ ls -la /etc/chrony/ /etc/chrony/sources.d/; cat /etc/chrony/sources.d/*; chronyc -N sources; } > /tmp/spike/chrony.txt 2>&1 || true",
      "snap list > /tmp/spike/snaps.txt 2>&1 || true",
      "{ sudo --version; ls --version; cp --version; visudo --version; } > /tmp/spike/tools.txt 2>&1 || true",
      "tar -C /tmp -czf /tmp/spike.tgz spike && chmod 644 /tmp/spike.tgz",
    ]
  }

  provisioner "file" {
    direction   = "download"
    source      = "/tmp/spike.tgz"
    destination = "${local.root}/spike-findings.tgz"
  }

  provisioner "file" {
    source      = "${local.images}/files/99-homelab.cfg"
    destination = "/tmp/99-homelab.cfg"
  }

  provisioner "shell" {
    execute_command = "echo '${var.build_password}' | sudo -S -E sh -eux '{{ .Path }}'"
    scripts         = ["${local.images}/scripts/base.sh"]
  }

  provisioner "ansible" {
    playbook_file    = "${local.images}/harden.yml"
    user             = "packer"
    use_proxy        = true
    ansible_env_vars = ["ANSIBLE_CONFIG=${local.images}/ansible.cfg"]
    extra_arguments  = ["--scp-extra-args", "'-O'", "--skip-tags", var.run_harden ? "none" : "all"]
  }

  provisioner "shell" {
    execute_command = "echo '${var.build_password}' | sudo -S -E sh -eux '{{ .Path }}'"
    scripts         = ["${local.images}/scripts/generalize.sh"]
  }

  post-processor "shell-local" {
    inline = [
      "set -eu",
      "cd '${local.output_dir}'",
      "tar --format ustar -cf '${local.version}.ova' '${local.version}.ovf' '${local.version}.mf' *.vmdk",
      "rm -f '${local.version}.ovf' '${local.version}.mf' *.vmdk",
      "if command -v sha256sum >/dev/null; then sha256sum '${local.version}.ova'; else shasum -a 256 '${local.version}.ova'; fi > '${local.version}.ova.sha256'",
    ]
  }
}
