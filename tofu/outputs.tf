output "ipv4" {
  description = "The address of the A record of the API"
  value       = hcloud_server.prod.ipv4_address
}
