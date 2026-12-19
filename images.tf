locals {
  ui_images = toset(["database.svg", "chart-column.svg"])
}
resource "aws_s3_bucket" "images" {
  region        = var.data_region
  bucket_prefix = "${var.project}-ui-"
}
resource "aws_s3_bucket_public_access_block" "images" {
  region                  = var.data_region
  bucket                  = aws_s3_bucket.images.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
resource "aws_s3_bucket_server_side_encryption_configuration" "images" {
  region = var.data_region
  bucket = aws_s3_bucket.images.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = local.use_cmk ? "aws:kms" : "AES256"
      kms_master_key_id = local.data_key
    }
  }
}
resource "aws_vpc_endpoint" "images" {
  region            = var.data_region
  vpc_id            = aws_vpc.data_hosts.id
  vpc_endpoint_type = "Gateway"
  service_name      = "com.amazonaws.${var.data_region}.s3"
  route_table_ids   = [aws_route_table.outbound["data"].id]
}
resource "aws_s3_bucket_policy" "images" {
  region = var.data_region
  bucket = aws_s3_bucket.images.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "RequireTLS"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.images.arn, "${aws_s3_bucket.images.arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
      {
        Sid       = "RequireDataHostGatewayEndpoint"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.images.arn}/*"
        Condition = {
          ArnEquals       = { "aws:PrincipalArn" = aws_iam_role.host["data"].arn }
          StringNotEquals = { "aws:SourceVpce" = aws_vpc_endpoint.images.id }
        }
      }
    ]
  })
  depends_on = [aws_s3_bucket_public_access_block.images]
}
resource "aws_iam_role_policy" "host_images" {
  name = "read-demo-images-over-s3-endpoint"
  role = aws_iam_role.host["data"].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = ["s3:GetObject"]
      Resource  = [for name in local.ui_images : "${aws_s3_bucket.images.arn}/ui/${name}"]
      Condition = { StringEquals = { "aws:SourceVpce" = aws_vpc_endpoint.images.id }, Bool = { "aws:SecureTransport" = "true" } }
    }]
  })
}
resource "aws_s3_object" "images" {
  region                 = var.data_region
  for_each               = local.ui_images
  bucket                 = aws_s3_bucket.images.id
  key                    = "ui/${each.key}"
  source                 = "${path.module}/assets/${each.key}"
  source_hash            = filemd5("${path.module}/assets/${each.key}")
  content_type           = "image/svg+xml"
  server_side_encryption = local.use_cmk ? "aws:kms" : "AES256"
  kms_key_id             = local.data_key
  depends_on             = [aws_s3_bucket_policy.images, aws_s3_bucket_server_side_encryption_configuration.images]
}
output "ui_image_bucket" {
  value = aws_s3_bucket.images.id
}
resource "aws_iam_role_policy" "web_images" {
  name = "read-ui-images"
  role = aws_iam_role.function["web"].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = [for name in local.ui_images : "${aws_s3_bucket.images.arn}/ui/${name}"]
    }]
  })
}
