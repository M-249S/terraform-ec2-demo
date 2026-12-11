terraform {
  required_version = ">= 1.11.0" # use_lockfile requires 1.10+; GA (non-experimental) from 1.11

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }

  # Remote state: shared and versioned in S3, instead of a local file only
  # one machine knows about. Locking uses S3's own native conditional-write
  # locking (use_lockfile) — the modern approach, no DynamoDB table needed.
  # The bucket is provisioned separately (see README "Remote state setup"),
  # not by this config itself, since Terraform can't manage the backend it
  # depends on to run.
  backend "s3" {
    bucket       = "terraform-state-417633266916"
    key          = "terraform-ec2-demo/terraform.tfstate"
    region       = "eu-north-1"
    use_lockfile = true
    encrypt      = true
  }
}

provider "aws" {
  region = var.aws_region
}

# Look up the latest official Ubuntu 22.04 AMI instead of hardcoding an ID
# that will eventually go stale or not exist in this region.
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical (official Ubuntu publisher)

  filter {
    name   = "name"
    values = [var.ubuntu_ami_name_filter]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# Suppressed finding AVD-AWS-0107 (ingress open to 0.0.0.0/0), HTTP rule only:
#   - Reason: HTTP (80) is a public web server by design, so this one rule
#     is intended, not a misconfiguration.
#   - SSH (22) is NOT covered by this reason: it has no default and must be
#     set through `allowed_ssh_cidr` (see variables.tf).
#   - Review by 2027-06-30, or when a load balancer with TLS replaces the
#     open HTTP rule. After the expiry date Trivy reports the finding again
#     and CI fails until the suppression is renewed or removed.
#trivy:ignore:AVD-AWS-0107:exp:2027-06-30
resource "aws_security_group" "web_sg" {
  name        = "${var.project_name}-sg"
  description = "Allow SSH and HTTP access"

  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.allowed_ssh_cidr]
  }

  ingress {
    description = "HTTP"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Egress is intentionally unrestricted: the instance needs outbound
  # internet access during boot to run `apt-get update`/`apt-get install
  # docker.io` and to pull the app image from GHCR via user_data. Narrowing
  # this would require a curated allowlist of package-mirror and registry
  # IPs, which is impractical and fragile for a demo.
  # Suppressed finding AVD-AWS-0104. Review by 2027-06-30; after that date
  # Trivy reports it again until the suppression is renewed or removed.
  #trivy:ignore:AVD-AWS-0104:exp:2027-06-30
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-sg"
  }
}

resource "aws_instance" "demo_server" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  vpc_security_group_ids = [aws_security_group.web_sg.id]

  # Require IMDSv2 (session-token-based metadata access) instead of the
  # optional v1 default — closes a well-known SSRF-to-credential-theft path.
  metadata_options {
    http_tokens   = "required"
    http_endpoint = "enabled"
  }

  # Encrypt the root EBS volume at rest.
  root_block_device {
    encrypted = true
  }

  user_data = templatefile("${path.module}/user_data.sh.tpl", {
    project_name = var.project_name
    docker_image = var.docker_image
    app_api_key  = var.app_api_key
  })

  tags = {
    Name = "${var.project_name}-instance"
  }
}
