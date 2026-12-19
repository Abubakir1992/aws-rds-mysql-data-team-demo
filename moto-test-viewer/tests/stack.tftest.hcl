mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-west-2a"] }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_prefix_list" {
    defaults = { id = "pl-12345678" }
  }
}

variables {
  account_id             = "123456789012"
  project                = "mtview-test123"
  moto_api_origin        = "https://fixture123.execute-api.us-east-1.amazonaws.com"
  moto_cognito_origin    = "https://fixture-test.auth.us-east-1.amazoncognito.com"
  moto_cognito_client_id = "examplefixtureid"
}

run "private_viewer" {
  command = apply
  assert {
    condition = (
      !aws_instance.viewer.associate_public_ip_address &&
      !aws_subnet.private.map_public_ip_on_launch &&
      length(aws_vpc_endpoint.private) == 3 &&
      length(aws_route_table.private.route) == 0 &&
      aws_vpc_endpoint.s3.vpc_endpoint_type == "Gateway" &&
      contains(aws_vpc_endpoint.s3.route_table_ids, aws_route_table.private.id)
    )
    error_message = "The EC2 viewer must have no public attach/route and use private SSM/Logs/S3 paths."
  }
  assert {
    condition = (
      aws_s3_bucket_public_access_block.viewer.restrict_public_buckets &&
      aws_s3_bucket_public_access_block.viewer.block_public_policy &&
      length(aws_s3_object.assets) == 4 &&
      jsondecode(aws_s3_bucket_policy.viewer.policy).Statement[0].Condition.Bool["aws:SecureTransport"] == "false" &&
      jsondecode(aws_iam_role_policy.assets_logs.policy).Statement[0].Condition.StringEquals["aws:SourceVpce"] == aws_vpc_endpoint.s3.id &&
      !can(jsondecode(aws_s3_object.config.content).fixtureToken)
    )
    error_message = "All source assets must be securely restricted and hosted configuration must exclude the local fixture token."
  }
}

run "refuse_plaintext_remote_api" {
  command = plan
  variables {
    moto_api_origin = "http://198.51.100.1"
  }
  expect_failures = [var.moto_api_origin]
}
