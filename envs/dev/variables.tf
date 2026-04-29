variable "app_name" {
  description = "Application name prefix used for resource naming"
  type        = string
}

variable "environment" {
  description = "Deployment environment"
  type        = string
}

variable "ami_id" {
  description = "AMI ID for EC2 instances"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID to deploy into"
  type        = string
}

variable "public_subnet_ids" {
  description = "Public subnet IDs for the ALB (minimum two AZs)"
  type        = list(string)
}

variable "private_subnet_ids" {
  description = "Private subnet IDs for ASG instances"
  type        = list(string)
}

variable "min_size" {
  description = "Minimum ASG instance count"
  type        = number
  default     = 1
}

variable "max_size" {
  description = "Maximum ASG instance count"
  type        = number
  default     = 4
}

variable "desired_capacity" {
  description = "Desired ASG instance count at launch"
  type        = number
  default     = 2
}
