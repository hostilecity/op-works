# UBI-SPIKE (#163): a hand build of Ubuntu 26.04 LTS on this standalone ESXi host, to learn what the real template
# (UBI-TEMPLATE) needs. spike.py runs it (docs/runbooks/ubuntu-spike.md); the console doesn't. It is in its own folder so
# its variables don't clash with debian13.pkr.hcl's.
#
# It runs images/'s base.sh and generalize.sh unchanged on purpose: guest.sh records what breaks under Ubuntu's sudo-rs
# and uutils. The hardening role runs on the clone instead, where its failures can't stop the build.

packer {
  required_plugins {
    vsphere = {
      source  = "github.com/hashicorp/vsphere"
      version = ">= 1.4.0, < 2.2.0" # below 2.2.0 for standalone ESXi, as debian13.pkr.hcl
    }
  }
}

# spike.py passes every variable in the environment (PKR_VAR_<name>).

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

variable "insecure_connection" {
  description = "Skip the ESXi certificate check: as tf-config/terraform.tfvars' vsphere_allow_unverified_ssl."
  type        = bool
  default     = false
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
  description = "Protected, as Debian's builds use: it reaches archive.ubuntu.com and security.ubuntu.com."
  type        = string
  default     = "Protected Network"
}

variable "vm_name" {
  description = "The build VM's name, the run's own: spike.py's clean removes it by this name."
  type        = string
}

variable "guest_id" {
  description = "OQ-11: spike.py tries several, ubuntu64Guest first."
  type        = string
  default     = "ubuntu64Guest"
}

variable "ubuntu_version" {
  description = "The ISO's point release, such as 26.04.1."
  type        = string
}

variable "iso_path" {
  description = "The ISO on this machine, under the run's own name: the datastore's copy gets the same name."
  type        = string
}

variable "iso_checksum" {
  description = "The ISO's SHA-256 from Ubuntu's SHA256SUMS."
  type        = string
}

variable "ssh_public_key" {
  type = string
}

variable "ssh_private_key_file" {
  type = string
}

variable "build_password" {
  description = "Temporary password for the build user."
  type        = string
  sensitive   = true
}

variable "output_dir" {
  type = string
}

variable "findings_dir" {
  type = string
}

locals {
  root   = abspath(path.root)
  images = abspath("${path.root}/..")
  # Packer has bcrypt() only ($2a$). The installer takes any hash, so guest.sh tests whether it lets the user in.
  user_data = templatefile("${path.root}/cd/user-data.pkrtpl", {
    build_password_hash = bcrypt(var.build_password)
    ssh_public_key      = var.ssh_public_key
  })
}

source "vsphere-iso" "ubuntu2604" {
  vcenter_server      = var.vsphere_server
  username            = var.vsphere_user
  password            = var.vsphere_password
  insecure_connection = var.insecure_connection

  datacenter = "ha-datacenter"
  host       = var.host
  datastore  = var.datastore

  vm_name              = var.vm_name
  guest_os_type        = var.guest_id
  firmware             = "bios"
  CPUs                 = 2
  RAM                  = 4096 # the live installer needs more than Debian's netinst
  disk_controller_type = ["pvscsi"]
  storage {
    disk_size             = 15360 # more than Debian's 10 GB until the spike says what a build uses
    disk_thin_provisioned = true
  }
  network_adapters {
    network      = var.network
    network_card = "vmxnet3"
  }

  iso_url      = var.iso_path
  iso_checksum = "sha256:${var.iso_checksum}"
  # The autoinstall, on a CD of its own that Packer makes here and uploads. Attached after the ISO, so the ISO boots.
  cd_label = "cidata"
  cd_content = {
    "user-data" = local.user_data
    "meta-data" = ""
  }
  remote_cache_cleanup = true # that CD; the ISO stays for a second try, and spike.py's clean deletes it
  remove_cdrom         = true

  # GRUB's console, not menu positions (they differ between point releases). Before the ---, so the installed system
  # doesn't get them: IPv6 off, as Protected Network hands out IPv6 addresses with no route out, and a quoted ';', which
  # the real template's ds=nocloud;s=... needs. guest.sh reads whether it got through. The live session starts neither
  # VMware's tools nor SSH: Packer keeps the first address that the tools report, so let it be the installed system's.
  boot_wait = "10s"
  boot_command = [
    "c<wait5>",
    "linux /casper/vmlinuz autoinstall ipv6.disable=1 systemd.mask=open-vm-tools.service systemd.mask=ssh.service systemd.mask=ssh.socket 'spike=a;b' ---<enter><wait10>",
    "initrd /casper/initrd<enter><wait15>",
    "boot<enter>"
  ]

  communicator           = "ssh"
  ssh_username           = "packer"
  ssh_private_key_file   = var.ssh_private_key_file
  ssh_timeout            = "60m"
  ip_wait_timeout        = "60m"
  ssh_handshake_attempts = 1000 # ssh_timeout decides

  shutdown_command = "echo '${var.build_password}' | sudo -S /sbin/shutdown -P now"

  convert_to_template = false
  destroy             = true
  export {
    name             = var.vm_name
    force            = true
    output_format    = "ovf"
    manifest         = "sha256"
    output_directory = var.output_dir
  }
  notes = "UBI-SPIKE hand build of Ubuntu ${var.ubuntu_version}. op-works images/spike-ubuntu2604."
}

build {
  sources = ["source.vsphere-iso.ubuntu2604"]

  provisioner "file" {
    sources = [
      "${local.root}/guest.sh",
      "${local.images}/scripts/base.sh",
      "${local.images}/scripts/generalize.sh",
      "${local.images}/files/99-homelab.cfg",
    ]
    destination = "/tmp/"
  }

  provisioner "file" {
    content     = var.build_password
    destination = "/tmp/build-password"
  }

  # Before base.sh changes anything: it replaces chrony with systemd-timesyncd and upgrades the kernel.
  provisioner "shell" {
    execute_command = "sudo -n sh '{{ .Path }}' < /dev/null"
    inline = [
      "install -d -m 0755 /run/spike",
      "install -m 0600 /tmp/guest.sh /tmp/base.sh /tmp/generalize.sh /tmp/build-password /run/spike/",
      "rm -f /tmp/build-password",
      "sh /run/spike/guest.sh findings",
    ]
  }

  provisioner "file" {
    direction   = "download"
    source      = "/run/spike/findings.txt"
    destination = "${var.findings_dir}/findings.txt"
  }

  provisioner "shell" {
    execute_command = "sudo -n sh '{{ .Path }}' < /dev/null"
    inline          = ["sh /run/spike/guest.sh scripts"]
  }

  provisioner "file" {
    direction   = "download"
    source      = "/run/spike/scripts.txt"
    destination = "${var.findings_dir}/scripts.txt"
  }

  post-processor "shell-local" {
    inline = [
      "set -eu",
      "cd '${var.output_dir}'",
      "tar --format ustar -cf '${var.vm_name}.ova' '${var.vm_name}.ovf' '${var.vm_name}.mf' *.vmdk",
      "rm -f '${var.vm_name}.ovf' '${var.vm_name}.mf' *.vmdk",
    ]
  }
}
