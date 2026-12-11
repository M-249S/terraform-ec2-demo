variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "eu-north-1"
}

variable "instance_type" {
  description = "EC2 instance type. Keep this Free Tier eligible (t3.micro or t2.micro) unless you mean to pay."
  type        = string
  default     = "t3.micro"
}

variable "project_name" {
  description = "Short name used to tag and name all resources created by this config"
  type        = string
  default     = "terraform-demo"
}

variable "allowed_ssh_cidr" {
  description = "CIDR block allowed to SSH into the instance, e.g. your own IP as 203.0.113.5/32 (find it with: curl ifconfig.me). There is deliberately no default, so SSH is never open to the internet by accident."
  type        = string

  validation {
    condition     = can(cidrhost(var.allowed_ssh_cidr, 0))
    error_message = "allowed_ssh_cidr must be a valid CIDR block, for example 203.0.113.5/32."
  }
}

variable "ubuntu_ami_name_filter" {
  description = "Name filter used to look up the latest matching Ubuntu AMI"
  type        = string
  default     = "ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"
}

variable "docker_image" {
  description = "The GHCR image (owner lowercased) to pull and run on boot. Must be a public package, or the instance needs registry credentials that this config does not provide."
  type        = string
  default     = "ghcr.io/m-249s/devops-cicd-project:latest"
}

variable "app_api_key" {
  description = "Value injected as API_KEY into the running container at boot — never baked into the image or written to a persistent file. Override in terraform.tfvars; never commit a real value."
  type        = string
  default     = "demo-value-override-me"
  sensitive   = true
}
