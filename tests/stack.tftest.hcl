mock_provider "aws" {
  mock_data "aws_route53_zone" {
    defaults = { name = "abubakir-data.com" }
  }
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:us-east-1:123456789012:certificate/12345678-1234-1234-1234-123456789012"
      domain_validation_options = [{
        domain_name           = "abubakir-data.com"
        resource_record_name  = "_mock.abubakir-data.com"
        resource_record_type  = "CNAME"
        resource_record_value = "_mock.acm-validations.aws"
      }]
    }
  }
  mock_resource "aws_route53_record" {
    defaults = { fqdn = "_mock.abubakir-data.com" }
  }
  mock_resource "aws_apigatewayv2_domain_name" {
    defaults = {
      domain_name_configuration = {
        target_domain_name = "d-mock.execute-api.us-east-1.amazonaws.com"
        hosted_zone_id     = "ZMOCKGATEWAY"
      }
    }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-1a", "us-east-1b"] }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws", dns_suffix = "amazonaws.com" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
  mock_resource "aws_cognito_user_pool" {
    defaults = { id = "us-east-1_Demo123" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/demo-role" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::moto-data-test-bucket" }
  }
  mock_resource "aws_kinesis_firehose_delivery_stream" {
    defaults = { arn = "arn:aws:firehose:us-east-1:123456789012:deliverystream/mock-demo" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-east-1:123456789012:log-group:/mock/demo" }
  }
  mock_resource "aws_lambda_function" {
    defaults = {
      arn        = "arn:aws:lambda:us-east-1:123456789012:function:mock-demo"
      invoke_arn = "arn:aws:apigateway:us-east-1:lambda:path/2015-03-31/functions/arn:aws:lambda:us-east-1:123456789012:function:mock-demo/invocations"
    }
  }
  mock_resource "aws_cloudwatch_metric_alarm" {
    defaults = { arn = "arn:aws:cloudwatch:us-east-1:123456789012:alarm:mock-demo" }
  }
  mock_resource "aws_db_instance" {
    defaults = {
      arn                = "arn:aws:rds:us-east-1:123456789012:db:moto-data-db"
      master_user_secret = [{ secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:demo-test" }]
    }
  }
  mock_resource "aws_apigatewayv2_api" {
    defaults = {
      api_endpoint  = "https://abc123.execute-api.us-east-1.amazonaws.com"
      execution_arn = "arn:aws:execute-api:us-east-1:123456789012:abc123"
    }
  }
}
variables {
  target_account_id = "123456789012"
}
run "default_apply_mock" {
  command = apply
  assert {
    condition = (
      length(aws_iam_role_policy.web_image_decrypt) == 0 &&
      alltrue([for asset in aws_s3_object.images : asset.server_side_encryption == "AES256"])
    )
    error_message = "Default state keeps the previous non-CMK settings and adds no KMS role policy."
  }
  assert {
    condition = (
      length(aws_s3_object.images) == 2 &&
      aws_s3_bucket.images.region == aws_instance.team["data"].region &&
      aws_s3_bucket_public_access_block.images.block_public_policy &&
      aws_vpc_endpoint.images.vpc_endpoint_type == "Gateway" &&
      aws_vpc_endpoint.images.region == aws_instance.team["data"].region &&
      contains(aws_vpc_endpoint.images.route_table_ids, aws_route_table.outbound["data"].id)
    )
    error_message = "Images must use a private bucket with a same-region gateway endpoint on the data route table."
  }
  assert {
    condition     = length(data.aws_route53_zone.app) == 0 && length(aws_acm_certificate.app) == 0 && length(aws_route53_record.app) == 0
    error_message = "The default demo must not look up DNS or create any DNS or certificate resources."
  }
  assert {
    condition     = aws_instance.team["platform"].region == "us-east-1" && aws_instance.team["data"].region == "us-west-2"
    error_message = "The team EC2 hosts must be in distinct regions."
  }
  assert {
    condition     = alltrue([for k, v in aws_efs_file_system.team : v.encrypted && v.region == aws_instance.team[k].region])
    error_message = "Each team must have encrypted EFS in its EC2 region."
  }
  assert {
    condition     = length(aws_s3_bucket.logs) == 3 && aws_cloudtrail.account[0].is_multi_region_trail
    error_message = "Expect two team archives and one multi-region account audit archive."
  }
  assert {
    condition     = aws_apigatewayv2_route.app["GET /api/leads"].authorization_type == "JWT" && aws_apigatewayv2_route.app["GET /api/analytics"].authorization_type == "JWT" && aws_apigatewayv2_route.app["POST /api/leads"].authorization_type == "NONE"
    error_message = "Only intake is public; data and analytics require authorization."
  }
  assert {
    condition     = aws_db_instance.leads.storage_encrypted && !aws_db_instance.leads.publicly_accessible && aws_db_instance.leads.engine == "mysql"
    error_message = "RDS must be standard MySQL, private, and encrypted."
  }
  assert {
    condition     = length(aws_cloudwatch_log_subscription_filter.archive) == 7 && alltrue([for a in aws_cloudwatch_metric_alarm.project : !a.actions_enabled])
    error_message = "Every app and host group must archive, with no outbound alarm actions."
  }
}
run "without_additional_trail" {
  command = plan
  variables {
    enable_account_trail = false
  }
  assert {
    condition     = length(aws_cloudtrail.account) == 0 && length(aws_s3_bucket.logs) == 2
    error_message = "Existing account trail mode must keep both team buckets."
  }
}
run "retention_guard" {
  command = plan
  variables {
    allow_demo_data_deletion = false
  }
  assert {
    condition     = aws_db_instance.leads.deletion_protection && alltrue([for b in aws_s3_bucket.logs : !b.force_destroy])
    error_message = "Retention guard must protect database and nonempty buckets."
  }
}
run "same_region_rejected" {
  command = plan
  variables {
    data_region = "us-east-1"
  }
  expect_failures = [var.data_region]
}

run "custom_domain_enabled_mock" {
  command = apply
  variables {
    custom_domain = {
      hostname = "abubakir-data.com"
      zone_id  = "ZMOCKPUBLIC"
    }
  }
  assert {
    condition     = output.public_form == "https://abubakir-data.com" && output.private_viewer == "https://abubakir-data.com/data"
    error_message = "Both public outputs must use the configured custom HTTPS origin."
  }
  assert {
    condition     = contains(aws_cognito_user_pool_client.web.callback_urls, "https://abubakir-data.com/data") && contains(aws_cognito_user_pool_client.web.logout_urls, "https://abubakir-data.com/data") && length(aws_cognito_user_pool_client.web.callback_urls) == 2
    error_message = "Cognito must allow the custom callback and logout URLs and retain the default API hostname."
  }
  assert {
    condition     = aws_route53_record.app[0].type == "A" && !aws_route53_record.app[0].allow_overwrite && !aws_route53_record.certificate[0].allow_overwrite
    error_message = "Apex DNS must use an alias A record without overwriting existing records."
  }
  assert {
    condition     = aws_apigatewayv2_api_mapping.app[0].api_id == aws_apigatewayv2_api.web.id && aws_apigatewayv2_route.app["GET /api/leads"].authorization_type == "JWT"
    error_message = "The custom host must reach the same API without opening the protected data endpoint."
  }
}

run "custom_domain_invalid_hostname" {
  command = plan
  variables {
    custom_domain = {
      hostname = "https://abubakir-data.com"
      zone_id  = "ZMOCKPUBLIC"
    }
  }
  expect_failures = [var.custom_domain]
}

run "fresh_stack_customer_kms" {
  command = apply
  variables {
    customer_kms_keys = {
      platform = "arn:aws:kms:us-east-1:123456789012:key/mrk-00000000000000000000000000000001"
      data     = "arn:aws:kms:us-west-2:123456789012:key/mrk-00000000000000000000000000000001"
    }
    accept_fresh_or_reviewed_kms_migration = true
  }
  assert {
    condition = (
      alltrue([for asset in aws_s3_object.images : asset.server_side_encryption == "aws:kms" && asset.kms_key_id == var.customer_kms_keys.data]) &&
      one(one(aws_s3_bucket_server_side_encryption_configuration.images.rule).apply_server_side_encryption_by_default).kms_master_key_id == var.customer_kms_keys.data &&
      alltrue([for group in aws_cloudwatch_log_group.host : group.kms_key_id == var.customer_kms_keys.platform]) &&
      aws_cloudtrail.account[0].kms_key_id == var.customer_kms_keys.platform
    )
    error_message = "S3 objects and bucket, CloudWatch Logs, and the CloudTrail trail must use their regional key."
  }
  assert {
    condition = (
      aws_db_instance.leads.kms_key_id == var.customer_kms_keys.platform &&
      aws_db_instance.leads.master_user_secret_kms_key_id == var.customer_kms_keys.platform &&
      aws_efs_file_system.team["data"].kms_key_id == var.customer_kms_keys.data &&
      alltrue([for fn in aws_lambda_function.app : fn.kms_key_arn == var.customer_kms_keys.platform && fn.source_kms_key_arn == var.customer_kms_keys.platform]) &&
      alltrue([for stream in aws_kinesis_firehose_delivery_stream.team : stream.server_side_encryption[0].key_type == "CUSTOMER_MANAGED_CMK" && stream.server_side_encryption[0].key_arn == var.customer_kms_keys.platform])
    )
    error_message = "New data stores, credentials, functions, and Firehose buffers must use the configured customer key."
  }
  assert {
    condition = (
      jsondecode(aws_iam_role_policy.host_image_decrypt[0].policy).Statement[0].Condition.StringEquals["kms:ViaService"] == "s3.us-west-2.amazonaws.com" &&
      jsondecode(aws_iam_role_policy.host_images.policy).Statement[0].Condition.StringEquals["aws:SourceVpce"] == aws_vpc_endpoint.images.id
    )
    error_message = "KMS should be scoped to regional S3 while the S3 read itself still requires the gateway endpoint."
  }
}
run "customer_kms_requires_explicit_ack" {
  command = plan
  variables {
    customer_kms_keys = {
      platform = "arn:aws:kms:us-east-1:123456789012:key/mrk-00000000000000000000000000000001"
      data     = "arn:aws:kms:us-west-2:123456789012:key/mrk-00000000000000000000000000000001"
    }
  }
  expect_failures = [var.accept_fresh_or_reviewed_kms_migration]
}
run "customer_kms_rejects_mismatched_replica" {
  command = plan
  variables {
    customer_kms_keys = {
      platform = "arn:aws:kms:us-east-1:123456789012:key/mrk-00000000000000000000000000000001"
      data     = "arn:aws:kms:us-west-2:123456789012:key/mrk-00000000000000000000000000000002"
    }
    accept_fresh_or_reviewed_kms_migration = true
  }
  expect_failures = [var.customer_kms_keys]
}
