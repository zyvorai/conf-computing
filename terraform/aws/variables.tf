variable "aws_region" {
  description = "AWS region for all resources"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name (e.g., production, staging)"
  type        = string
  default     = "production"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.100.0.0/16"
}

variable "availability_zones" {
  description = "List of availability zones"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
}

variable "private_subnet_cidrs" {
  description = "CIDR blocks for private subnets (Fargate tasks)"
  type        = list(string)
  default     = ["10.100.1.0/24", "10.100.2.0/24"]
}

variable "public_subnet_cidrs" {
  description = "CIDR blocks for public subnets (NAT gateways)"
  type        = list(string)
  default     = ["10.100.101.0/24", "10.100.102.0/24"]
}

variable "ecr_repository_arns" {
  description = "ARNs of ECR repositories that Fargate tasks need to pull from"
  type        = list(string)
}

variable "k3s_api_endpoint" {
  description = "K3s API server endpoint (for virtual-kubelet connectivity)"
  type        = string
}

variable "bare_metal_public_ips" {
  description = "Public IPs of bare metal servers (for security group rules)"
  type        = list(string)
}

variable "lab_domain" {
  description = "Base domain for lab subdomains (e.g., labs.yourdomain.com)"
  type        = string
}

variable "default_lab_cpu" {
  description = "Default CPU units for Fargate lab tasks (1024 = 1 vCPU)"
  type        = number
  default     = 2048
}

variable "default_lab_memory" {
  description = "Default memory (MiB) for Fargate lab tasks"
  type        = number
  default     = 4096
}
