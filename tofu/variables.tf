variable "location" {
  description = "Hetzner location, in the EU. Changing it replaces the server"
  type        = string
  default     = "nbg1"
}

variable "server_type" {
  description = "x86, 4 vCPU, 8 GB"
  type        = string
  default     = "cx33"
}

variable "ssh_public_key_file" {
  description = "The public key allowed to log in as root"
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}
