locals {
  name-suffix = "${var.region}-${var.environment}"
  ssh_enabled = length(var.ssh_allowed_cidrs) > 0
}

# Data element fetching the AMI ID of Ubuntu 24.04 LTS
data "aws_ami" "ubuntu" {
  most_recent = true
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
  # AWS ID of the Canonical organisation
  owners = ["099720109477"]
}

# HTTP Ingress Security Group Module
module "http_sg_ingress" {
  source = "./modules/securitygroup"

  sg_name        = "http_sg_ingress"
  sg_description = "Allow Port 80 from anywhere"
  environment    = var.environment
  type           = "ingress"
  from_port      = 80
  to_port        = 80
  protocol       = "tcp"
  cidr_blocks    = ["0.0.0.0/0"]
}

# Generic Egress Security Group Module
module "generic_sg_egress" {
  source = "./modules/securitygroup"

  sg_name        = "generic_sg_egress"
  sg_description = "Allow server to connect to outbound internet"
  environment    = var.environment
  type           = "egress"
  from_port      = 0
  to_port        = 65535
  protocol       = "tcp"
  cidr_blocks    = ["0.0.0.0/0"]
}

# SSH Ingress Security Group Module, only created when ssh_allowed_cidrs is set
module "ssh_sg_ingress" {
  source = "./modules/securitygroup"
  count  = local.ssh_enabled ? 1 : 0

  sg_name        = "ssh_sg_ingress"
  sg_description = "Allow Port 22 from trusted CIDRs"
  environment    = var.environment
  type           = "ingress"
  from_port      = 22
  to_port        = 22
  protocol       = "tcp"
  cidr_blocks    = var.ssh_allowed_cidrs
}

# IAM role so the instance can be reached with SSM Session Manager instead of SSH
resource "aws_iam_role" "ec2_ssm" {
  name = "ec2-ssm-${local.name-suffix}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ec2_ssm" {
  role       = aws_iam_role.ec2_ssm.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ec2_ssm" {
  name = "ec2-ssm-${local.name-suffix}"
  role = aws_iam_role.ec2_ssm.name
}

# AWS EC2 Resource creation: runs the app container (port 80) and Postgres
resource "aws_instance" "app_server" {
  ami           = data.aws_ami.ubuntu.id
  instance_type = var.instance_type
  vpc_security_group_ids = concat(
    [module.http_sg_ingress.sg_id, module.generic_sg_egress.sg_id],
    module.ssh_sg_ingress[*].sg_id,
  )
  key_name             = local.ssh_enabled ? var.ssh_key_name : null
  iam_instance_profile = aws_iam_instance_profile.ec2_ssm.name

  user_data = templatefile("${path.module}/scripts/user_data.sh", {
    app_image = var.app_image
  })
  # A change to the startup script only takes effect on a fresh instance
  user_data_replace_on_change = true

  # Require IMDSv2 session tokens
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 10
    encrypted   = true
  }

  tags = {
    env  = var.environment
    Name = "ec2-${local.name-suffix}"
  }
}

# Keep existing state: the instance used to be called apache2_server
moved {
  from = aws_instance.apache2_server
  to   = aws_instance.app_server
}

moved {
  from = module.ssh_sg_ingress
  to   = module.ssh_sg_ingress[0]
}
