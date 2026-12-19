terraform {
  required_version = ">= 1.11, < 2.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.25.0"
    }
  }
}

provider "aws" {
  region              = var.region
  allowed_account_ids = [var.account_id]
  default_tags {
    tags = { Project = var.project, Environment = "disposable-viewer", ManagedBy = "Terraform" }
  }
}
variable "region" {
  type    = string
  default = "us-west-2"
  validation {
    condition     = can(regex("^us-(east|west)-[0-9]+$", var.region))
    error_message = "Choose a US commercial AWS region."
  }
}
variable "account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "Use the verified sandbox account ID."
  }
}
variable "project" {
  type = string
  validation {
    condition     = can(regex("^mtview-[a-z0-9]{6,12}$", var.project))
    error_message = "Use a unique mtview- prefix followed by 6-12 lowercase letters or digits."
  }
}
variable "moto_api_origin" {
  type = string
  validation {
    condition     = can(regex("^https://[a-z0-9]+\\.execute-api\\.[a-z0-9-]+\\.amazonaws\\.com$", var.moto_api_origin))
    error_message = "Use the separate Moto test HTTPS execute-api origin, with no path or trailing slash."
  }
}
variable "moto_cognito_origin" {
  type = string
  validation {
    condition     = can(regex("^https://[a-z0-9-]+\\.auth\\.[a-z0-9-]+\\.amazoncognito\\.com$", var.moto_cognito_origin))
    error_message = "Use the separate Moto test Cognito hosted HTTPS origin, with no path or trailing slash."
  }
}
variable "moto_cognito_client_id" {
  type = string
  validation {
    condition     = can(regex("^[a-z0-9]{10,64}$", var.moto_cognito_client_id))
    error_message = "Use the public (no client secret) test OAuth client ID."
  }
}
variable "customer_kms_key_arn" {
  type    = string
  default = null
  validation {
    condition     = var.customer_kms_key_arn == null ? true : can(regex("^arn:aws:kms:${var.region}:${var.account_id}:key/(mrk-[a-f0-9]{32}|[a-f0-9-]{36})$", var.customer_kms_key_arn))
    error_message = "The optional regional customer key must be in this sandbox region and account."
  }
}

data "aws_availability_zones" "current" {
  state = "available"
}
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}
data "aws_prefix_list" "s3" {
  name = "com.amazonaws.${var.region}.s3"
}
locals {
  sources = {
    "serve.py"       = "${path.module}/serve.py"
    "web/index.html" = "${path.module}/web/index.html"
    "web/style.css"  = "${path.module}/web/style.css"
    "web/viewer.mjs" = "${path.module}/web/viewer.mjs"
  }
  interface_services = toset(["ssm", "ssmmessages", "logs"])
  hosted_config = jsonencode({
    mode     = "aws"
    api      = var.moto_api_origin
    cognito  = var.moto_cognito_origin
    clientId = var.moto_cognito_client_id
  })
  use_kms       = var.customer_kms_key_arn != null
  sse_algorithm = local.use_kms ? "aws:kms" : "AES256"
  object_keys   = concat([for path in keys(local.sources) : "viewer/${path}"], ["viewer/config.json"])
}

resource "aws_vpc" "viewer" {
  cidr_block           = "10.91.0.0/24"
  enable_dns_support   = true
  enable_dns_hostnames = true
}
resource "aws_subnet" "private" {
  vpc_id                  = aws_vpc.viewer.id
  cidr_block              = "10.91.0.0/26"
  availability_zone       = data.aws_availability_zones.current.names[0]
  map_public_ip_on_launch = false
}
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.viewer.id
}
resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}
resource "aws_security_group" "viewer" {
  name   = "${var.project}-viewer"
  vpc_id = aws_vpc.viewer.id
}
resource "aws_security_group" "endpoints" {
  name   = "${var.project}-endpoints"
  vpc_id = aws_vpc.viewer.id
}
resource "aws_vpc_security_group_egress_rule" "s3_https" {
  security_group_id = aws_security_group.viewer.id
  prefix_list_id    = data.aws_prefix_list.s3.id
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}
resource "aws_vpc_security_group_egress_rule" "aws_https" {
  security_group_id            = aws_security_group.viewer.id
  referenced_security_group_id = aws_security_group.endpoints.id
  from_port                    = 443
  to_port                      = 443
  ip_protocol                  = "tcp"
}
resource "aws_vpc_security_group_ingress_rule" "endpoint_https" {
  security_group_id            = aws_security_group.endpoints.id
  referenced_security_group_id = aws_security_group.viewer.id
  from_port                    = 443
  to_port                      = 443
  ip_protocol                  = "tcp"
}
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.viewer.id
  vpc_endpoint_type = "Gateway"
  service_name      = "com.amazonaws.${var.region}.s3"
  route_table_ids   = [aws_route_table.private.id]
}
resource "aws_vpc_endpoint" "private" {
  for_each            = local.interface_services
  vpc_id              = aws_vpc.viewer.id
  vpc_endpoint_type   = "Interface"
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  private_dns_enabled = true
  security_group_ids  = [aws_security_group.endpoints.id]
  subnet_ids          = [aws_subnet.private.id]
}

resource "aws_s3_bucket" "viewer" {
  bucket_prefix = "${var.project}-"
}
resource "aws_s3_bucket_public_access_block" "viewer" {
  bucket                  = aws_s3_bucket.viewer.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
resource "aws_s3_bucket_server_side_encryption_configuration" "viewer" {
  bucket = aws_s3_bucket.viewer.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = local.sse_algorithm
      kms_master_key_id = var.customer_kms_key_arn
    }
  }
}
resource "aws_s3_bucket_policy" "viewer" {
  bucket = aws_s3_bucket.viewer.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.viewer.arn, "${aws_s3_bucket.viewer.arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
      {
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.viewer.arn}/*"
        Condition = {
          ArnEquals       = { "aws:PrincipalArn" = aws_iam_role.viewer.arn }
          StringNotEquals = { "aws:SourceVpce" = aws_vpc_endpoint.s3.id }
        }
      }
    ]
  })
  depends_on = [aws_s3_bucket_public_access_block.viewer]
}
resource "aws_s3_object" "assets" {
  for_each               = local.sources
  bucket                 = aws_s3_bucket.viewer.id
  key                    = "viewer/${each.key}"
  source                 = each.value
  source_hash            = filemd5(each.value)
  server_side_encryption = local.sse_algorithm
  kms_key_id             = var.customer_kms_key_arn
  depends_on             = [aws_s3_bucket_policy.viewer, aws_s3_bucket_server_side_encryption_configuration.viewer]
}
resource "aws_s3_object" "config" {
  bucket                 = aws_s3_bucket.viewer.id
  key                    = "viewer/config.json"
  content                = local.hosted_config
  content_type           = "application/json"
  server_side_encryption = local.sse_algorithm
  kms_key_id             = var.customer_kms_key_arn
  depends_on             = [aws_s3_bucket_policy.viewer, aws_s3_bucket_server_side_encryption_configuration.viewer]
}

resource "aws_cloudwatch_log_group" "viewer" {
  name              = "/${var.project}/moto-test-viewer"
  retention_in_days = 7
  kms_key_id        = var.customer_kms_key_arn
}
resource "aws_iam_role" "viewer" {
  name = var.project
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" } }]
  })
}
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.viewer.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}
resource "aws_iam_role_policy" "assets_logs" {
  role = aws_iam_role.viewer.name
  name = "viewer-assets-and-logs"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = "s3:GetObject"
        Resource  = [for key in local.object_keys : "${aws_s3_bucket.viewer.arn}/${key}"]
        Condition = { StringEquals = { "aws:SourceVpce" = aws_vpc_endpoint.s3.id }, Bool = { "aws:SecureTransport" = "true" } }
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
        Resource = ["${aws_cloudwatch_log_group.viewer.arn}:*"]
      }
    ]
  })
}
resource "aws_iam_role_policy" "kms" {
  count = local.use_kms ? 1 : 0
  role  = aws_iam_role.viewer.name
  name  = "decrypt-viewer-assets-via-regional-s3"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "kms:Decrypt"
      Resource = var.customer_kms_key_arn
      Condition = {
        StringEquals = {
          "kms:ViaService"                   = "s3.${var.region}.amazonaws.com"
          "kms:EncryptionContext:aws:s3:arn" = [for key in local.object_keys : "${aws_s3_bucket.viewer.arn}/${key}"]
        }
      }
    }]
  })
}
resource "aws_iam_instance_profile" "viewer" {
  name = var.project
  role = aws_iam_role.viewer.name
}
resource "aws_instance" "viewer" {
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.private.id
  associate_public_ip_address = false
  iam_instance_profile        = aws_iam_instance_profile.viewer.name
  vpc_security_group_ids      = [aws_security_group.viewer.id]
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  root_block_device {
    encrypted             = true
    kms_key_id            = var.customer_kms_key_arn
    volume_type           = "gp3"
    volume_size           = 8
    delete_on_termination = true
  }
  user_data = templatefile("${path.module}/bootstrap.sh.tftpl", {
    bucket    = aws_s3_bucket.viewer.id
    region    = var.region
    log_group = aws_cloudwatch_log_group.viewer.name
    revision  = sha256(join("", concat([for path in values(local.sources) : filesha256(path)], [sha256(local.hosted_config)])))
  })
  user_data_replace_on_change = true
  tags                        = { Name = var.project }
  depends_on = [
    aws_vpc_endpoint.private, aws_route_table_association.private, aws_vpc_security_group_egress_rule.s3_https,
    aws_vpc_security_group_egress_rule.aws_https, aws_vpc_security_group_ingress_rule.endpoint_https,
    aws_s3_object.assets, aws_s3_object.config, aws_iam_role_policy.assets_logs, aws_iam_role_policy.kms,
    aws_iam_role_policy_attachment.ssm
  ]
}

output "instance_id" {
  value = aws_instance.viewer.id
}
output "viewer_origin" {
  value = "http://localhost:8766"
}
