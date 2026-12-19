locals {
  archives = toset(concat(keys(local.teams), var.enable_account_trail ? ["account"] : []))
  subscriptions = merge(
    { for k, v in local.functions : "lambda-${k}" => { group = aws_cloudwatch_log_group.function[k].name, team = v } },
    { for k, v in local.teams : "host-${k}" => { group = aws_cloudwatch_log_group.host[k].name, team = k } },
    { "api" = { group = aws_cloudwatch_log_group.api.name, team = "platform" }, "mysql" = { group = aws_cloudwatch_log_group.mysql.name, team = "data" } }
  )
}
resource "aws_s3_bucket" "logs" {
  for_each      = local.archives
  bucket        = "${local.stem}-${each.key}"
  force_destroy = var.allow_demo_data_deletion
  tags          = { Scope = each.key }
}
resource "aws_s3_bucket_public_access_block" "logs" {
  for_each                = local.archives
  bucket                  = aws_s3_bucket.logs[each.key].id
  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = true
  restrict_public_buckets = true
}
resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  for_each = local.archives
  bucket   = aws_s3_bucket.logs[each.key].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = local.use_cmk ? "aws:kms" : "AES256"
      kms_master_key_id = local.platform_key
    }
  }
}
resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  for_each = local.archives
  bucket   = aws_s3_bucket.logs[each.key].id
  rule {
    id     = "demo-log-expiry"
    status = "Enabled"
    filter {}
    expiration {
      days = each.key == "account" ? 180 : 90
    }
    abort_incomplete_multipart_upload { days_after_initiation = 7 }
  }
}
resource "aws_s3_bucket_policy" "trail" {
  count  = var.enable_account_trail ? 1 : 0
  bucket = aws_s3_bucket.logs["account"].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Principal = { Service = "cloudtrail.amazonaws.com" }, Action = "s3:GetBucketAcl", Resource = aws_s3_bucket.logs["account"].arn, Condition = { StringEquals = { "aws:SourceArn" = local.trail_arn } } },
      { Effect = "Allow", Principal = { Service = "cloudtrail.amazonaws.com" }, Action = "s3:PutObject", Resource = "${aws_s3_bucket.logs["account"].arn}/AWSLogs/${var.target_account_id}/*", Condition = { StringEquals = { "aws:SourceArn" = local.trail_arn, "s3:x-amz-acl" = "bucket-owner-full-control" } } }
    ]
  })
  depends_on = [aws_s3_bucket_public_access_block.logs]
}
resource "aws_cloudtrail" "account" {
  count                         = var.enable_account_trail ? 1 : 0
  name                          = local.trail_name
  s3_bucket_name                = aws_s3_bucket.logs["account"].id
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_logging                = true
  enable_log_file_validation    = true
  kms_key_id                    = local.platform_key
  event_selector {
    include_management_events = true
    read_write_type           = "All"
  }
  depends_on = [aws_s3_bucket_policy.trail, aws_s3_bucket_server_side_encryption_configuration.logs]
}
resource "aws_cloudwatch_log_group" "function" {
  for_each          = local.functions
  name              = "/aws/lambda/${var.project}-${each.key}"
  kms_key_id        = local.platform_key
  retention_in_days = var.log_retention_days
  tags              = { Team = each.value }
}
resource "aws_cloudwatch_log_group" "host" {
  for_each          = local.teams
  name              = "/${var.project}/ec2/${each.key}"
  kms_key_id        = local.platform_key
  retention_in_days = var.log_retention_days
  tags              = { Team = each.key }
}
resource "aws_cloudwatch_log_group" "mysql" {
  name              = "/aws/rds/instance/${var.project}-db/error"
  kms_key_id        = local.platform_key
  retention_in_days = var.log_retention_days
  tags              = { Team = "data" }
}
resource "aws_cloudwatch_log_group" "api" {
  name              = "/${var.project}/api"
  kms_key_id        = local.platform_key
  retention_in_days = var.log_retention_days
  tags              = { Team = "platform" }
}
resource "aws_iam_role" "firehose" {
  for_each           = local.teams
  name               = "${var.project}-${each.key}-firehose"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "firehose.amazonaws.com" } }] })
}
resource "aws_iam_role_policy" "firehose" {
  for_each = local.teams
  role     = aws_iam_role.firehose[each.key].name
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = ["s3:GetBucketLocation", "s3:ListBucket", "s3:ListBucketMultipartUploads"], Resource = aws_s3_bucket.logs[each.key].arn },
    { Effect = "Allow", Action = ["s3:AbortMultipartUpload", "s3:GetObject", "s3:PutObject"], Resource = "${aws_s3_bucket.logs[each.key].arn}/*" }
  ] })
}
resource "aws_kinesis_firehose_delivery_stream" "team" {
  for_each    = local.teams
  name        = "${var.project}-${each.key}-logs"
  destination = "extended_s3"
  server_side_encryption {
    enabled  = true
    key_type = local.use_cmk ? "CUSTOMER_MANAGED_CMK" : "AWS_OWNED_CMK"
    key_arn  = local.platform_key
  }
  extended_s3_configuration {
    role_arn            = aws_iam_role.firehose[each.key].arn
    bucket_arn          = aws_s3_bucket.logs[each.key].arn
    kms_key_arn         = local.platform_key
    buffering_interval  = 60
    buffering_size      = 1
    prefix              = "cloudwatch/!{timestamp:yyyy/MM/dd/HH}/"
    error_output_prefix = "delivery-errors/!{firehose:error-output-type}/!{timestamp:yyyy/MM/dd}/"
    # CloudWatch already sends gzip; a second compression layer is unnecessary.
    compression_format = "UNCOMPRESSED"
  }
  depends_on = [aws_iam_role_policy.firehose_archive_key, aws_iam_role_policy.firehose, aws_s3_bucket_server_side_encryption_configuration.logs]
}
resource "aws_iam_role" "subscription" {
  for_each           = local.teams
  name               = "${var.project}-${each.key}-cw-delivery"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "logs.amazonaws.com" }, Condition = { StringLike = { "aws:SourceArn" = "arn:${local.partition}:logs:${var.region}:${var.target_account_id}:*" } } }] })
}
resource "aws_iam_role_policy" "subscription" {
  for_each = local.teams
  role     = aws_iam_role.subscription[each.key].name
  policy   = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = ["firehose:PutRecord", "firehose:PutRecordBatch"], Resource = aws_kinesis_firehose_delivery_stream.team[each.key].arn }] })
}
resource "aws_cloudwatch_log_subscription_filter" "archive" {
  for_each        = local.subscriptions
  name            = "archive-to-${each.value.team}"
  log_group_name  = each.value.group
  filter_pattern  = ""
  destination_arn = aws_kinesis_firehose_delivery_stream.team[each.value.team].arn
  role_arn        = aws_iam_role.subscription[each.value.team].arn
  depends_on      = [aws_iam_role_policy.subscription]
}
locals {
  alarms = merge(
    { for k, v in local.functions : "lambda-${k}-errors" => { ns = "AWS/Lambda", metric = "Errors", stat = "Sum", threshold = 2, dimensions = { FunctionName = aws_lambda_function.app[k].function_name } } },
    { for k, v in local.teams : "ec2-${k}-status" => { ns = "AWS/EC2", metric = "StatusCheckFailed", stat = "Maximum", threshold = 1, dimensions = { InstanceId = aws_instance.team[k].id } } },
    { for k, v in local.teams : "archive-${k}-delivery" => { ns = "AWS/Firehose", metric = "DeliveryToS3.Success", stat = "Average", threshold = 1, dimensions = { DeliveryStreamName = aws_kinesis_firehose_delivery_stream.team[k].name } } },
    { "api-5xx" = { ns = "AWS/ApiGateway", metric = "5xx", stat = "Sum", threshold = 2, dimensions = { ApiId = aws_apigatewayv2_api.web.id } } }
  )
}
resource "aws_cloudwatch_metric_alarm" "project" {
  region              = each.key == "ec2-data-status" ? var.data_region : var.region
  for_each            = local.alarms
  alarm_name          = "${var.project}-${each.key}"
  namespace           = each.value.ns
  metric_name         = each.value.metric
  dimensions          = each.value.dimensions
  statistic           = each.value.stat
  period              = 300
  evaluation_periods  = 1
  threshold           = each.value.threshold
  comparison_operator = startswith(each.key, "archive-") ? "LessThanThreshold" : "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  actions_enabled     = false
}
resource "aws_cloudwatch_query_definition" "api_errors" {
  name            = "${var.project}/API error and latency analytics"
  log_group_names = [aws_cloudwatch_log_group.api.name]
  query_string    = "fields route, status, durationMs | stats count(*) as requests, pct(durationMs, 95) as p95Ms by route, status, bin(5m) | sort requests desc"
}
resource "aws_cloudwatch_query_definition" "host_events" {
  for_each        = local.teams
  name            = "${var.project}/${each.key} host events"
  log_group_names = [aws_cloudwatch_log_group.host[each.key].name]
  query_string    = "fields @timestamp, @logStream, @message | filter @message like /(?i)(error|failed|denied|sudo|storage_ready)/ | sort @timestamp desc | limit 100"
}
resource "aws_cloudwatch_dashboard" "project" {
  dashboard_name = var.project
  dashboard_body = jsonencode({ widgets = [
    { type = "alarm", x = 0, y = 0, width = 24, height = 4, properties = { title = "Health (no notification actions)", alarms = [for k, a in aws_cloudwatch_metric_alarm.project : a.arn if k != "ec2-data-status"] } },
    { type = "metric", x = 0, y = 4, width = 12, height = 6, properties = { title = "API traffic and server errors", region = var.region, period = 300, stat = "Sum", metrics = [["AWS/ApiGateway", "Count", "ApiId", aws_apigatewayv2_api.web.id], ["AWS/ApiGateway", "5xx", "ApiId", aws_apigatewayv2_api.web.id]] } },
    { type = "metric", x = 12, y = 4, width = 12, height = 6, properties = { title = "API p95 latency", region = var.region, period = 300, stat = "p95", metrics = [["AWS/ApiGateway", "Latency", "ApiId", aws_apigatewayv2_api.web.id]] } },
    { type = "metric", x = 0, y = 10, width = 12, height = 6, properties = { title = "RDS MySQL CPU and connections", region = var.region, period = 300, metrics = [["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", aws_db_instance.leads.identifier], ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", aws_db_instance.leads.identifier]] } },
    { type = "metric", x = 12, y = 10, width = 12, height = 6, properties = { title = "Log delivery to S3", region = var.region, period = 300, metrics = [for k, v in aws_kinesis_firehose_delivery_stream.team : ["AWS/Firehose", "DeliveryToS3.Success", "DeliveryStreamName", v.name]] } }
  ] })
}

# Unattached policies: attach only to your own team/audit roles after review.
resource "aws_iam_policy" "team_log_reader" {
  for_each = local.teams
  name     = "${var.project}-${each.key}-log-reader"
  policy = jsonencode({ Version = "2012-10-17", Statement = concat([
    { Effect = "Allow", Action = ["s3:ListBucket", "s3:GetBucketLocation"], Resource = aws_s3_bucket.logs[each.key].arn },
    { Effect = "Allow", Action = "s3:GetObject", Resource = "${aws_s3_bucket.logs[each.key].arn}/*" },
    { Effect = "Allow", Action = ["logs:DescribeLogGroups", "logs:DescribeQueries", "logs:GetQueryResults", "logs:StopQuery"], Resource = "*" },
    { Effect = "Allow", Action = ["logs:DescribeLogStreams", "logs:GetLogEvents", "logs:FilterLogEvents", "logs:StartQuery"], Resource = concat(
      flatten([for k, v in local.functions : [aws_cloudwatch_log_group.function[k].arn, "${aws_cloudwatch_log_group.function[k].arn}:*"] if v == each.key]),
      [aws_cloudwatch_log_group.host[each.key].arn, "${aws_cloudwatch_log_group.host[each.key].arn}:*"],
      each.key == "platform" ? [aws_cloudwatch_log_group.api.arn, "${aws_cloudwatch_log_group.api.arn}:*"] : [aws_cloudwatch_log_group.mysql.arn, "${aws_cloudwatch_log_group.mysql.arn}:*"]
    ) }
    ], local.use_cmk ? [{
      Effect = "Allow", Action = ["kms:Decrypt"], Resource = local.platform_key
      Condition = {
        StringEquals = { "kms:ViaService" = local.platform_s3 }
        StringLike   = { "kms:EncryptionContext:aws:s3:arn" = "${aws_s3_bucket.logs[each.key].arn}/*" }
      }
  }] : []) })
}
resource "aws_iam_policy" "audit_reader" {
  count = var.enable_account_trail ? 1 : 0
  name  = "${var.project}-account-log-reader"
  policy = jsonencode({ Version = "2012-10-17", Statement = concat([
    { Effect = "Allow", Action = ["s3:ListBucket", "s3:GetBucketLocation"], Resource = aws_s3_bucket.logs["account"].arn },
    { Effect = "Allow", Action = "s3:GetObject", Resource = "${aws_s3_bucket.logs["account"].arn}/*" }
    ], local.use_cmk ? [{
      Effect = "Allow", Action = ["kms:Decrypt"], Resource = local.platform_key
      Condition = {
        StringEquals = { "kms:ViaService" = local.platform_s3 }
        StringLike   = { "kms:EncryptionContext:aws:cloudtrail:arn" = "arn:${local.partition}:cloudtrail:*:${var.target_account_id}:trail/${local.trail_name}" }
      }
  }] : []) })
}
output "archive_reader_policy_arns" {
  value = merge({ for k, v in aws_iam_policy.team_log_reader : k => v.arn }, var.enable_account_trail ? { account = aws_iam_policy.audit_reader[0].arn } : {})
}
