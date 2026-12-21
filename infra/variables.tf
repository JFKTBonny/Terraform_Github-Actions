# Variable Declaration
# Values set as workspace variables in Terraform Cloud override these defaults.
variable "environment" {
  description = "The environment e.g uat or prod or dev"
  type        = string
  default     = "dev"
}

variable "region" {
  description = "The region where we wish to deploy to"
  type        = string
  default     = "us-east-1"
}

variable "ssh_key_name" {
  description = "Name of an existing EC2 key pair. Only useful when ssh_allowed_cidrs is set."
  type        = string
  default     = null
}

variable "ssh_allowed_cidrs" {
  description = "CIDR blocks allowed to SSH to the instance, e.g. [\"203.0.113.4/32\"]. Empty means no SSH; use SSM Session Manager instead."
  type        = list(string)
  default     = []

  validation {
    condition     = !contains(var.ssh_allowed_cidrs, "0.0.0.0/0")
    error_message = "Do not open SSH to the whole internet; use your own IP (x.x.x.x/32) or SSM Session Manager."
  }
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "app_image" {
  description = "Public Docker image the instance runs, e.g. myuser/gitops-terraform:latest. Set by the infra workflow."
  type        = string
}
