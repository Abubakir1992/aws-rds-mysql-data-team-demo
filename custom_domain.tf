variable "custom_domain" {
  type = object({
    hostname = string
    zone_id  = string
  })
  default     = null
  description = "Optional HTTPS hostname and its existing public Route 53 zone in the same account. Null creates no DNS or certificate resources."
  validation {
    condition = var.custom_domain == null ? true : (
      length(var.custom_domain.hostname) <= 253 &&
      can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]([a-z0-9-]{0,61}[a-z0-9])?$", var.custom_domain.hostname)) &&
      can(regex("^Z[A-Z0-9]+$", var.custom_domain.zone_id))
    )
    error_message = "Provide a lowercase hostname without a URL or trailing dot and an existing Route 53 zone ID starting with Z."
  }
}

locals {
  custom_domain_enabled = var.custom_domain != null
  browser_base_url      = local.custom_domain_enabled ? "https://${var.custom_domain.hostname}" : aws_apigatewayv2_api.web.api_endpoint
  browser_callback_urls = local.custom_domain_enabled ? [
    "${aws_apigatewayv2_api.web.api_endpoint}/data",
    "${local.browser_base_url}/data",
  ] : ["${aws_apigatewayv2_api.web.api_endpoint}/data"]
}

data "aws_route53_zone" "app" {
  count        = local.custom_domain_enabled ? 1 : 0
  zone_id      = var.custom_domain.zone_id
  private_zone = false

  lifecycle {
    postcondition {
      condition = self.private_zone == false && (
        var.custom_domain.hostname == trimsuffix(self.name, ".") ||
        endswith(var.custom_domain.hostname, ".${trimsuffix(self.name, ".")}")
      )
      error_message = "The existing Route 53 zone must be public and authoritative for the selected hostname."
    }
  }
}

resource "aws_acm_certificate" "app" {
  count             = local.custom_domain_enabled ? 1 : 0
  domain_name       = var.custom_domain.hostname
  validation_method = "DNS"
  depends_on        = [data.aws_route53_zone.app]

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "certificate" {
  count           = local.custom_domain_enabled ? 1 : 0
  zone_id         = data.aws_route53_zone.app[0].zone_id
  name            = one(aws_acm_certificate.app[0].domain_validation_options).resource_record_name
  type            = one(aws_acm_certificate.app[0].domain_validation_options).resource_record_type
  records         = [one(aws_acm_certificate.app[0].domain_validation_options).resource_record_value]
  ttl             = 300
  allow_overwrite = false
}

resource "aws_acm_certificate_validation" "app" {
  count                   = local.custom_domain_enabled ? 1 : 0
  certificate_arn         = aws_acm_certificate.app[0].arn
  validation_record_fqdns = [aws_route53_record.certificate[0].fqdn]
}

resource "aws_apigatewayv2_domain_name" "app" {
  count       = local.custom_domain_enabled ? 1 : 0
  domain_name = var.custom_domain.hostname

  domain_name_configuration {
    certificate_arn = aws_acm_certificate_validation.app[0].certificate_arn
    endpoint_type   = "REGIONAL"
    security_policy = "TLS_1_2"
  }
}

resource "aws_apigatewayv2_api_mapping" "app" {
  count       = local.custom_domain_enabled ? 1 : 0
  api_id      = aws_apigatewayv2_api.web.id
  domain_name = aws_apigatewayv2_domain_name.app[0].domain_name
  stage       = aws_apigatewayv2_stage.default.id
}

resource "aws_route53_record" "app" {
  count           = local.custom_domain_enabled ? 1 : 0
  zone_id         = data.aws_route53_zone.app[0].zone_id
  name            = var.custom_domain.hostname
  type            = "A"
  allow_overwrite = false

  alias {
    name                   = aws_apigatewayv2_domain_name.app[0].domain_name_configuration[0].target_domain_name
    zone_id                = aws_apigatewayv2_domain_name.app[0].domain_name_configuration[0].hosted_zone_id
    evaluate_target_health = false
  }

  depends_on = [aws_apigatewayv2_api_mapping.app]
}
