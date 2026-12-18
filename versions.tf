terraform {
  required_version = ">= 1.11, < 2.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.25.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7.0"
    }
  }
}
provider "aws" {
  region              = var.region
  allowed_account_ids = [var.target_account_id]
  default_tags {
    tags = { Project = var.project, Environment = "demo", ManagedBy = "Terraform" }
  }
}
variable "target_account_id" {
  type        = string
  description = "Intended AWS account ID; prevents accidental deployment to another account."
  validation {
    condition     = can(regex("^[0-9]{12}$", var.target_account_id))
    error_message = "Enter the 12-digit AWS account ID."
  }
}
variable "region" {
  type    = string
  default = "us-east-1"
}
variable "data_region" {
  type        = string
  default     = "us-west-2"
  description = "Region for the data-team EC2, EBS and EFS."
  validation {
    condition     = var.data_region != var.region
    error_message = "Choose different platform and data regions."
  }
}
variable "project" {
  type    = string
  default = "moto-data"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{3,14}[a-z0-9]$", var.project))
    error_message = "Use 5–16 lowercase characters, starting with a letter and ending with a letter or number."
  }
}
variable "enable_account_trail" {
  type        = bool
  default     = true
  description = "Creates a separate multi-region management-event trail. Disable if policy forbids a second trail."
}
variable "allow_demo_data_deletion" {
  type        = bool
  default     = true
  description = "When true, destroy deletes demo records, disks and log bucket contents. Never set true for real records."
}
variable "log_retention_days" {
  type    = number
  default = 30
  validation {
    condition     = contains([14, 30, 60, 90], var.log_retention_days)
    error_message = "Choose 14, 30, 60 or 90."
  }
}
variable "db_engine_version" {
  type        = string
  default     = "8.4"
  description = "RDS MySQL major version or an available exact patch version."
}
data "aws_partition" "current" {}
data "aws_availability_zones" "available" {
  state = "available"
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}
data "aws_availability_zones" "host" {
  for_each = local.teams
  region   = local.team_regions[each.key]
  state    = "available"
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}
data "aws_ssm_parameter" "al2023" {
  for_each = local.teams
  region   = local.team_regions[each.key]
  name     = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}
locals {
  team_regions = { platform = var.region, data = var.data_region }
  stem         = "${var.project}-${var.target_account_id}-${var.region}"
  teams        = { platform = 0, data = 1 }
  partition    = data.aws_partition.current.partition
  trail_name   = "${var.project}-account"
  trail_arn    = "arn:${local.partition}:cloudtrail:${var.region}:${var.target_account_id}:trail/${local.trail_name}"
}
