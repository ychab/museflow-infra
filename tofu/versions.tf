terraform {
  required_version = ">= 1.13"

  required_providers {
    hcloud = {
      source  = "hetznercloud/hcloud"
      version = "1.72.0"
    }
  }

  # The state is the memory of OpenTofu: what it created, and its IDs. It lives in a private R2 bucket, apart from the
  # backups, with its own token. Nothing secret or personal is written here: the endpoint and the keys come from
  # AWS_ENDPOINT_URL_S3, AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY (docs/server.md).
  backend "s3" {
    bucket = "museflow-tofu-state"
    key    = "prod.tfstate"
    region = "auto"
    # Refuses a second `apply` while one is running
    use_lockfile = true
    # R2 speaks S3 but is not AWS: none of these AWS checks has an answer there
    use_path_style              = true
    skip_credentials_validation = true
    skip_metadata_api_check     = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_s3_checksum            = true
  }
}

# The token comes from HCLOUD_TOKEN
provider "hcloud" {}
