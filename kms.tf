variable "customer_kms_keys" {
  description = "Optional pre-existing, enabled symmetric multi-Region KMS key ARNs. Use only for a new stack or a separately reviewed migration. Null preserves existing encryption."
  type        = object({ platform = string, data = string })
  default     = null
  nullable    = true

  validation {
    condition = var.customer_kms_keys == null ? true : alltrue([
      can(regex("^arn:aws[a-z-]*:kms:${var.region}:${var.target_account_id}:key/mrk-[0-9a-f]{32}$", var.customer_kms_keys.platform)),
      can(regex("^arn:aws[a-z-]*:kms:${var.data_region}:${var.target_account_id}:key/mrk-[0-9a-f]{32}$", var.customer_kms_keys.data)),
      try(split("/", var.customer_kms_keys.platform)[1] == split("/", var.customer_kms_keys.data)[1], false)
    ])
    error_message = "Supply the same multi-Region key ID as two key ARNs in this account, one in each configured region."
  }
}
variable "accept_fresh_or_reviewed_kms_migration" {
  description = "Explicit acknowledgement of a fresh state or individually approved KMS migration. Not a live apply authorization."
  type        = bool
  default     = false
  validation {
    condition     = var.customer_kms_keys == null || var.accept_fresh_or_reviewed_kms_migration
    error_message = "Do not enable customer KMS on an existing stack without a reviewed migration plan. Set the acknowledgement only for a fresh stack or an explicitly approved migration."
  }
}

locals {
  use_cmk      = var.customer_kms_keys != null
  platform_key = local.use_cmk ? var.customer_kms_keys.platform : null
  data_key     = local.use_cmk ? var.customer_kms_keys.data : null
  kms_keys     = { platform = local.platform_key, data = local.data_key }
  platform_s3  = "s3.${var.region}.${data.aws_partition.current.dns_suffix}"
  data_s3      = "s3.${var.data_region}.${data.aws_partition.current.dns_suffix}"
  secret_via   = "secretsmanager.${var.region}.${data.aws_partition.current.dns_suffix}"

  # Keep the KMS authorization separate from S3's EC2 SourceVpce condition.
  image_decrypt = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "kms:Decrypt"
      Resource = local.data_key
      Condition = {
        StringEquals = {
          "kms:ViaService"                   = local.data_s3
          "kms:EncryptionContext:aws:s3:arn" = [for name in local.ui_images : "${aws_s3_bucket.images.arn}/ui/${name}"]
        }
      }
    }]
  })
}
resource "aws_iam_role_policy" "host_image_decrypt" {
  count  = local.use_cmk ? 1 : 0
  name   = "decrypt-demo-images-via-s3"
  role   = aws_iam_role.host["data"].name
  policy = local.image_decrypt
}
resource "aws_iam_role_policy" "web_image_decrypt" {
  count  = local.use_cmk ? 1 : 0
  name   = "decrypt-ui-images-via-s3"
  role   = aws_iam_role.function["web"].name
  policy = local.image_decrypt
}
resource "aws_iam_role_policy" "secret_decrypt" {
  for_each = local.use_cmk ? { for k, v in local.functions : k => v if k != "web" } : {}
  name     = "decrypt-managed-db-secret-via-secretsmanager"
  role     = aws_iam_role.function[each.key].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "kms:Decrypt"
      Resource = local.platform_key
      Condition = {
        StringEquals = {
          "kms:ViaService"                  = local.secret_via
          "kms:EncryptionContext:SecretARN" = aws_db_instance.leads.master_user_secret[0].secret_arn
        }
      }
    }]
  })
}
resource "aws_iam_role_policy" "firehose_archive_key" {
  for_each = local.use_cmk ? local.teams : {}
  name     = "encrypt-archive-via-s3"
  role     = aws_iam_role.firehose[each.key].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["kms:Decrypt", "kms:GenerateDataKey"]
      Resource = local.platform_key
      Condition = {
        StringEquals = { "kms:ViaService" = local.platform_s3 }
        StringLike   = { "kms:EncryptionContext:aws:s3:arn" = "${aws_s3_bucket.logs[each.key].arn}/*" }
      }
    }]
  })
}
