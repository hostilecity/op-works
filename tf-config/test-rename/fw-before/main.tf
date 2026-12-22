# The aliases under the old name. 192.0.2.10 is a documentation address: nothing has it.
locals {
  name  = "spike-old"
  hosts = { "spike-old" = { alias = "spike_old_host", host = "192.0.2.10" } }
  ports = { "spike-old/https" = { alias = "spike_old_https" } }
}
