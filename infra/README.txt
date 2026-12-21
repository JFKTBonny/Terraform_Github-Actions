# Practical GitOps

## Chapter 5 - Github Actions - Infra

main.tf - EC2 instance (Ubuntu 24.04, IMDSv2, encrypted disk), security groups, SSM role
output.tf - Stores all output definitions (IP, app URL, SSM command)
providers.tf - Stores all provider configurations
backend.tf / gha.hcl - Terraform Cloud backend
terraform.auto.tfvars - Stores values of variable definitions
variables.tf - Stores all variable definitions
scripts/user_data.sh - Installs Docker and runs the app + Postgres with Docker Compose
.terraform.lock.hcl - Pinned provider versions (commit this file)

app_image is written to app.auto.tfvars by the infra workflow. For a local plan pass it yourself:
  terraform plan -var app_image=<dockerhub-user>/gitops-terraform:latest
