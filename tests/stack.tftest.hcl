mock_provider "aws" {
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
