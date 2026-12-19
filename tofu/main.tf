locals {
  # One definition of the K3s version, shared with the local cluster: K3S_IMAGE of the Makefile (`v1.2.3-k3s1` there,
  # `v1.2.3+k3s1` for the installer)
  k3s_image   = regex("K3S_IMAGE \\?= rancher/k3s:(v[0-9.]+)-(k3s[0-9]+)", file("${path.module}/../Makefile"))
  k3s_version = "${local.k3s_image[0]}+${local.k3s_image[1]}"

  # The sha256 of install.sh of each K3s version: it runs as root. A new version without its line stops the `plan`
  k3s_install_sha256 = {
    "v1.37.3+k3s1" = "ed01f89fd977bf20ac1516bbebf8370bf3ddbaa55dac8aba610956a4c78cc00b"
  }
}


resource "hcloud_ssh_key" "admin" {
  name       = "museflow-admin"
  public_key = trimspace(file(pathexpand(var.ssh_public_key_file)))
}

# Outside the VM, as K3s writes its own iptables rules and bypasses a firewall of the host. What is not listed is closed,
# the Kubernetes API (6443) included: kubectl goes through an SSH tunnel.
resource "hcloud_firewall" "server" {
  name = "museflow-prod"

  rule {
    description = "ssh"
    direction   = "in"
    protocol    = "tcp"
    port        = "22"
    source_ips  = ["0.0.0.0/0", "::/0"]
  }

  rule {
    description = "http"
    direction   = "in"
    protocol    = "tcp"
    port        = "80"
    source_ips  = ["0.0.0.0/0", "::/0"]
  }

  rule {
    description = "https"
    direction   = "in"
    protocol    = "tcp"
    port        = "443"
    source_ips  = ["0.0.0.0/0", "::/0"]
  }
}

resource "hcloud_server" "prod" {
  name         = "museflow-prod"
  server_type  = var.server_type
  location     = var.location
  image        = "ubuntu-26.04"
  ssh_keys     = [hcloud_ssh_key.admin.id]
  firewall_ids = [hcloud_firewall.server.id]
  user_data = templatefile("${path.module}/cloud-init.yaml", {
    k3s_version        = local.k3s_version
    k3s_install_sha256 = local.k3s_install_sha256[local.k3s_version]
  })

  # Each of these three would DELETE the server, and its data, to create a new one. They only apply to a server created
  # from nothing: to apply a change on purpose, `tofu apply -replace=hcloud_server.prod` (docs/server.md).
  lifecycle {
    ignore_changes = [image, ssh_keys, user_data]
  }
}
