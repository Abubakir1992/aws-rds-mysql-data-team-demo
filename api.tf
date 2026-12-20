resource "aws_apigatewayv2_api" "web" {
  name          = "${var.project}-web"
  protocol_type = "HTTP"
}
resource "aws_cognito_user_pool" "staff" {
  name = "${var.project}-staff"
  admin_create_user_config {
    allow_admin_create_user_only = true
  }
  account_recovery_setting {
    recovery_mechanism {
      name     = "admin_only"
      priority = 1
    }
  }
  mfa_configuration = "OPTIONAL"
  software_token_mfa_configuration {
    enabled = true
  }
  password_policy {
    minimum_length = 14
  }
}
resource "aws_cognito_user_group" "data" {
  name         = "data-team"
  user_pool_id = aws_cognito_user_pool.staff.id
}
resource "aws_cognito_user_pool_domain" "staff" {
  domain       = local.stem
  user_pool_id = aws_cognito_user_pool.staff.id
}
resource "aws_cognito_user_pool_client" "web" {
  name                                 = "${var.project}-browser"
  user_pool_id                         = aws_cognito_user_pool.staff.id
  generate_secret                      = false
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = ["openid"]
  supported_identity_providers         = ["COGNITO"]
  callback_urls                        = local.browser_callback_urls
  logout_urls                          = local.browser_callback_urls
  access_token_validity                = 30
  id_token_validity                    = 30
  refresh_token_validity               = 1
  token_validity_units {
    access_token  = "minutes"
    id_token      = "minutes"
    refresh_token = "days"
  }
  prevent_user_existence_errors = "ENABLED"
  enable_token_revocation       = true
}
resource "aws_apigatewayv2_authorizer" "staff" {
  api_id           = aws_apigatewayv2_api.web.id
  name             = "staff"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]
  jwt_configuration {
    audience = [aws_cognito_user_pool_client.web.id]
    issuer   = "https://cognito-idp.${var.region}.${data.aws_partition.current.dns_suffix}/${aws_cognito_user_pool.staff.id}"
  }
}
locals {
  functions = { web = "platform", intake = "platform", viewer = "data" }
  routes = {
    "GET /"                        = "web"
    "GET /data"                    = "web"
    "GET /app.js"                  = "web"
    "GET /style.css"               = "web"
    "GET /config"                  = "web"
    "GET /images/database.svg"     = "web"
    "GET /images/chart-column.svg" = "web"
    "POST /api/leads"              = "intake"
    "GET /api/leads"               = "viewer"
    "GET /api/analytics"           = "viewer"
  }
  login_url = "https://${aws_cognito_user_pool_domain.staff.domain}.auth.${var.region}.amazoncognito.com"
}
data "archive_file" "app" {
  type        = "zip"
  source_dir  = "${path.module}/build/bash-lambda"
  output_path = "${path.module}/.lambda.zip"
}
resource "aws_iam_role" "function" {
  for_each           = local.functions
  name               = "${var.project}-${each.key}-lambda"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "lambda.amazonaws.com" } }] })
}
resource "aws_iam_role_policy" "function" {
  for_each = local.functions
  role     = aws_iam_role.function[each.key].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{ Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.function[each.key].arn}:*" }],
      each.key == "web" ? [] : [
        { Effect = "Allow", Action = "secretsmanager:GetSecretValue", Resource = aws_db_instance.leads.master_user_secret[0].secret_arn }
      ]
    )
  })
}
resource "aws_iam_role_policy" "function_vpc" {
  for_each = { for k, v in local.functions : k => v if k != "web" }
  role     = aws_iam_role.function[each.key].name
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = ["ec2:CreateNetworkInterface", "ec2:DescribeNetworkInterfaces", "ec2:DescribeSubnets", "ec2:DeleteNetworkInterface", "ec2:AssignPrivateIpAddresses", "ec2:UnassignPrivateIpAddresses"], Resource = "*" }
  ] })
}
resource "aws_lambda_function" "app" {
  for_each           = local.functions
  function_name      = "${var.project}-${each.key}"
  runtime            = "provided.al2023"
  handler            = each.key
  filename           = data.archive_file.app.output_path
  source_code_hash   = data.archive_file.app.output_base64sha256
  kms_key_arn        = local.platform_key
  source_kms_key_arn = local.platform_key
  role               = aws_iam_role.function[each.key].arn
  timeout            = 15
  memory_size        = 256
  environment {
    variables = each.key == "web" ? {
      IMAGE_BUCKET = aws_s3_bucket.images.id
      IMAGE_REGION = var.data_region
      LOGIN_URL    = local.login_url
      CLIENT_ID    = aws_cognito_user_pool_client.web.id
      } : {
      DB_HOST    = aws_db_instance.leads.address
      SECRET_ARN = aws_db_instance.leads.master_user_secret[0].secret_arn
      DB_NAME    = aws_db_instance.leads.db_name
    }
  }
  tags = { Team = each.value }
  dynamic "vpc_config" {
    for_each = each.key == "web" ? [] : [1]
    content {
      subnet_ids         = [for subnet in aws_subnet.db : subnet.id]
      security_group_ids = [aws_security_group.lambda.id]
    }
  }
  depends_on = [aws_iam_role_policy.web_image_decrypt, aws_iam_role_policy.secret_decrypt, aws_s3_object.images, aws_iam_role_policy.web_images, aws_iam_role_policy.function, aws_iam_role_policy.function_vpc, aws_vpc_endpoint.secrets, aws_vpc_security_group_ingress_rule.mysql, aws_vpc_security_group_egress_rule.mysql, aws_vpc_security_group_ingress_rule.secrets, aws_vpc_security_group_egress_rule.secrets]
}
resource "aws_apigatewayv2_integration" "app" {
  for_each               = local.functions
  api_id                 = aws_apigatewayv2_api.web.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.app[each.key].invoke_arn
  integration_method     = "POST"
  payload_format_version = "2.0"
}
resource "aws_apigatewayv2_route" "app" {
  for_each             = local.routes
  api_id               = aws_apigatewayv2_api.web.id
  route_key            = each.key
  target               = "integrations/${aws_apigatewayv2_integration.app[each.value].id}"
  authorization_type   = each.value == "viewer" ? "JWT" : "NONE"
  authorizer_id        = each.value == "viewer" ? aws_apigatewayv2_authorizer.staff.id : null
  authorization_scopes = each.value == "viewer" ? ["openid"] : null
}
resource "aws_lambda_permission" "apigw" {
  for_each      = local.functions
  statement_id  = "AllowProjectApiGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.app[each.key].function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.web.execution_arn}/*/*/*"
}
resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.web.id
  name        = "$default"
  auto_deploy = true
  default_route_settings {
    throttling_burst_limit   = 20
    throttling_rate_limit    = 10
    detailed_metrics_enabled = true
  }
  route_settings {
    route_key                = aws_apigatewayv2_route.app["POST /api/leads"].route_key
    throttling_burst_limit   = 4
    throttling_rate_limit    = 2
    detailed_metrics_enabled = true
  }
  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api.arn
    format          = jsonencode({ requestId = "$context.requestId", at = "$context.requestTimeEpoch", route = "$context.routeKey", status = "$context.status", durationMs = "$context.responseLatency" })
  }
}
output "public_form" { value = local.browser_base_url }
output "private_viewer" { value = "${local.browser_base_url}/data" }
output "cognito_pool_id" { value = aws_cognito_user_pool.staff.id }
output "host_ids" { value = { for k, v in aws_instance.team : k => v.id } }
output "efs_ids" { value = { for k, v in aws_efs_file_system.team : k => v.id } }
output "log_buckets" { value = { for k, v in aws_s3_bucket.logs : k => v.id } }
output "dashboard_name" { value = aws_cloudwatch_dashboard.project.dashboard_name }
