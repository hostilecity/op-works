# Ubuntu 26.04 LTS base image for the homelab (UBI-TEMPLATE, #166; ADR 0020), built as debian13.pkr.hcl is: one OVA,
# output/<version>/<version>.ova, with a SHA-256 beside it, and no build VM left. What differs is the installer:
# Ubuntu's live server ISO, answered by an autoinstall (http/user-data.pkrtpl). What it needs was measured in CI
# (docs/backlog/specs/ubi-spike.md), where the Ubuntu spike workflow still installs from this folder's own files.
#
# In a folder of its own: Packer reads every template in the folder it runs in, and this one's variables are Debian's.
# The scripts, the hardening role and cloud-init's settings are the ones Debian's image uses, in the folder above.

packer {
  required_plugins {
    vsphere = {
      source = "github.com/hashicorp/vsphere"
      # Below 2.2.0 for a standalone ESXi host, as in debian13.pkr.hcl.
      version = ">= 1.4.0, < 2.2.0"
    }
    # Runs the CIS-aligned hardening role (P3-HARDEN) from the build machine, through Packer's SSH session.
    ansible = {
      source  = "github.com/hashicorp/ansible"
      version = ">= 1.1.0, < 2.0.0"
    }
  }
}

# ---- connection (from the environment or an ignored *.pkrvars.hcl, never committed) ----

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

# ---- placement: matches tf-config/host.tf ----

variable "datacenter" {
  description = "A standalone ESXi host's datacenter is always ha-datacenter."
  type        = string
  default     = "ha-datacenter"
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
  description = "The build VM's port group. The console's worker passes its IMAGE_BUILD_NETWORK when that is set (docs/runbooks/image-tenant.md)."
  type        = string
  default     = "Protected Network"
}

variable "folder" {
  description = "VM folder for templates. Empty means the datacenter's root."
  type        = string
  default     = ""
}

# ---- what to build ----

variable "os_version" {
  description = "Point release of Ubuntu 26.04 LTS to build, for example 26.04.1."
  type        = string

  validation {
    condition     = can(regex("^26\\.04(\\.[0-9]{1,2})?$", var.os_version))
    error_message = "The os_version is 26.04 or one of its point releases, such as 26.04.1."
  }
}

variable "image_version" {
  description = "Image name, set once per build: ubuntu2604-YYYY-wNN from the console's worker."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]+$", var.image_version))
    error_message = "Set image_version: lower case letters, digits, dots and hyphens."
  }
}

variable "guest_id" {
  description = "vSphere guest OS id. The console's test boot takes the same one from config/image_families.yml (OQ-11)."
  type        = string
  default     = "ubuntu64Guest"
}

variable "disk_gb" {
  description = "Template disk size. Clones grow from here. 3.6 GB were used in CI after base.sh, and the installer needs room for a second kernel."
  type        = number
  default     = 15
}

variable "iso_checksum" {
  description = "SHA-256 of the live server ISO, as the console's worker read it from Ubuntu's SHA256SUMS, whose signature it checked. Empty: Packer reads SHA256SUMS itself, over HTTPS alone."
  type        = string
  default     = ""

  validation {
    condition     = var.iso_checksum == "" || can(regex("^[0-9a-f]{64}$", var.iso_checksum))
    error_message = "The iso_checksum is 64 lower-case hex digits, or empty."
  }
}

variable "output_root" {
  description = "Where output/<version>/ goes. Empty: images/output. The console's worker uses its volume (/rails/storage/images)."
  type        = string
  default     = ""
}

variable "insecure_connection" {
  description = "Skip checking the host's certificate, as a hand build on the LAN does. The console's worker sets false and trusts the pinned certificate (P3-BUILD)."
  type        = bool
  default     = true
}

variable "preseed_url" {
  description = "The folder the installer fetches its autoinstall from, ending in /. Empty: Packer's own HTTP server, right for a hand build. The console's worker writes it for the preseed server on the console host (P3-BUILD)."
  type        = string
  default     = ""

  validation {
    condition     = var.preseed_url == "" || can(regex("^http://[0-9.]+:[0-9]+/[0-9a-f]{32}/$", var.preseed_url))
    error_message = "The preseed_url is http://<address>:<port>/<32 hex digits>/, or empty."
  }
}

variable "admin_user" {
  description = "The admin user cloud-init creates on each VM (admin_user in tf-config/shared.tfvars), as which the console's worker signs in. The image gives it passwordless sudo, so the worker's Ansible runs on any VM made from it. The console's worker passes the VM access user from Settings."
  type        = string
  default     = "engineer"

  validation {
    condition     = can(regex("^[a-z_][a-z0-9_-]{0,31}$", var.admin_user))
    error_message = "The admin_user must be a Linux user name: lowercase letters, digits, _ and -."
  }
}

variable "build_password" {
  description = "Temporary password for the build user, removed at the end of the build."
  type        = string
  sensitive   = true
}

locals {
  iso_base = "https://releases.ubuntu.com/26.04"
  version  = var.image_version
  # Absolute, so shell steps that cd elsewhere still find what Packer wrote (path.root is "." for `packer build .`).
  root       = abspath(path.root)
  images     = abspath("${path.root}/..")
  output_dir = "${var.output_root != "" ? var.output_root : "${local.root}/output"}/${local.version}"
  answers    = var.preseed_url != "" ? var.preseed_url : "http://{{ .HTTPIP }}:{{ .HTTPPort }}/"
  # Holds the build user's password only as a crypt hash.
  user_data = templatefile("${path.root}/http/user-data.pkrtpl", { build_password_hash = bcrypt(var.build_password) })
}

source "vsphere-iso" "ubuntu2604" {
  vcenter_server      = var.vsphere_server
  username            = var.vsphere_user
  password            = var.vsphere_password
  insecure_connection = var.insecure_connection

  datacenter = var.datacenter
  host       = var.host
  datastore  = var.datastore
  folder     = var.folder

  vm_name              = local.version
  guest_os_type        = var.guest_id
  firmware             = "bios"
  CPUs                 = 2
  RAM                  = 4096 # the live installer runs from memory
  disk_controller_type = ["pvscsi"]
  storage {
    disk_size             = var.disk_gb * 1024
    disk_thin_provisioned = true
  }
  network_adapters {
    network      = var.network
    network_card = "vmxnet3"
  }

  # The ISO is downloaded and checked before it is uploaded: a mismatch stops the build before anything is installed.
  iso_url      = "${local.iso_base}/ubuntu-${var.os_version}-live-server-amd64.iso"
  iso_checksum = var.iso_checksum != "" ? "sha256:${var.iso_checksum}" : "file:${local.iso_base}/SHA256SUMS"
  remove_cdrom = true

  http_content = var.preseed_url == "" ? { "/user-data" = local.user_data, "/meta-data" = "" } : {}

  # GRUB's console, as menu positions differ between point releases. In single quotes the ; reaches the installer. All of
  # it before the ---, so that the installed system doesn't get it: IPv6 off, as Debian's installer (Protected Network
  # hands out IPv6 addresses with no route out), and neither VMware's tools nor SSH in the live session. Packer keeps the
  # first address that the tools report and signs in to whatever answers there, so both must be the installed system's.
  boot_wait = "10s"
  boot_command = [
    "c<wait5>",
    "linux /casper/vmlinuz autoinstall ipv6.disable=1 systemd.mask=open-vm-tools.service systemd.mask=ssh.service systemd.mask=ssh.socket 'ds=nocloud;s=${local.answers}' ---<enter><wait10>",
    "initrd /casper/initrd<enter><wait15>",
    "boot<enter>"
  ]

  communicator = "ssh"
  ssh_username = "packer"
  ssh_password = var.build_password
  # An install can take 25 minutes, and the plugin's own wait for an address is 30. One that failed shows its error on
  # the VM's screen until this time is up (docs/runbooks/ubuntu-image.md).
  ip_wait_timeout        = "60m"
  ssh_timeout            = "60m"
  ssh_handshake_attempts = 1000 # ssh_timeout decides

  shutdown_command = "echo '${var.build_password}' | sudo -S /sbin/shutdown -P now"

  # Standalone ESXi: no templates. Export one OVA and remove the build VM.
  convert_to_template = false
  destroy             = true
  export {
    name             = local.version
    force            = true
    output_format    = "ovf" # "ova" here needs Broadcom's ovftool; tar packs it below instead
    manifest         = "sha256"
    output_directory = local.output_dir
  }
  notes = "Built by Packer from Ubuntu ${var.os_version} live server. op-works images/ubuntu2604."
}

build {
  sources = ["source.vsphere-iso.ubuntu2604"]

  provisioner "file" {
    source      = "${local.images}/files/99-homelab.cfg"
    destination = "/tmp/99-homelab.cfg"
  }

  provisioner "shell" {
    execute_command = "echo '${var.build_password}' | sudo -S sh -eux '{{ .Path }}'"
    # wait-first-boot.sh: Packer can sign in while the first boot is still at work.
    scripts = ["${local.images}/scripts/wait-first-boot.sh", "${local.images}/scripts/base.sh"]
  }

  # The CIS-aligned hardening (P3-HARDEN, FR-3.4): roles/harden, through Packer's SSH session (no password is sent;
  # the build user's sudo needs none until generalize.sh).
  provisioner "ansible" {
    playbook_file = "${local.images}/harden.yml"
    user          = "packer"
    use_proxy     = true
    # images/ansible.cfg alone: roles from roles/, pipelining, no host key prompt for Packer's proxy (review R94-1).
    ansible_env_vars = ["ANSIBLE_CONFIG=${local.images}/ansible.cfg"]
    extra_arguments  = ["--scp-extra-args", "'-O'", "--extra-vars", "harden_admin_user=${var.admin_user}"]
  }

  # The package list the build recorded (P3-BUILD), taken after the hardening role and before generalize.sh cleans up: installed packages only (not
  # those removed with their configuration left), sorted, so one week's list compares with the next.
  provisioner "shell" {
    inline = ["dpkg-query -W -f='$${db:Status-Status} $${Package} $${Version}\\n' | awk '$1 == \"installed\" { print $2, $3 }' | sort > /tmp/packages.txt"]
  }

  provisioner "file" {
    direction   = "download"
    source      = "/tmp/packages.txt"
    destination = "${local.root}/packages.txt"
  }

  provisioner "shell" {
    execute_command = "echo '${var.build_password}' | sudo -S sh -eux '{{ .Path }}'"
    scripts         = ["${local.images}/scripts/generalize.sh"]
  }

  # Pack the exported OVF into one OVA and write a checksum beside it. An OVA is a ustar
  # archive with the descriptor first, then the manifest, then the disks, so tar makes it
  # without ovftool. shasum ships with macOS and most Linux distributions.
  post-processor "shell-local" {
    inline = [
      "set -eu",
      "cd '${local.output_dir}'",
      "tar --format ustar -cf '${local.version}.ova' '${local.version}.ovf' '${local.version}.mf' *.vmdk",
      "rm -f '${local.version}.ovf' '${local.version}.mf' *.vmdk",
      "if command -v sha256sum >/dev/null; then sha256sum '${local.version}.ova'; else shasum -a 256 '${local.version}.ova'; fi > '${local.version}.ova.sha256'",
      "mv '${local.root}/packages.txt' packages.txt",
    ]
  }

  # Packer records what it built; the weekly build reads this (P3-BUILD).
  post-processor "manifest" {
    output     = "${path.root}/manifest.json"
    strip_path = true
    custom_data = {
      os_version    = var.os_version
      image_version = local.version
      ova_path      = "${local.output_dir}/${local.version}.ova"
    }
  }
}
