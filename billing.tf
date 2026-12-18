variable "enable_demo_budget" {
  type        = bool
  default     = false
  description = "Create a read-only monthly demo spend tracker in AWS Budgets. The Project cost allocation tag must already be activated in Billing."
}

variable "demo_budget_usd" {
  type        = number
  default     = 15
  description = "Monthly spend target, not a hard spending cap."
  validation {
    condition     = var.demo_budget_usd > 0
    error_message = "Enter a budget greater than zero."
  }
}

# Scope by the existing Project cost allocation tag; no notification recipients
# or budget actions. This does not change payment or account billing settings.
resource "aws_budgets_budget" "demo" {
  count        = var.enable_demo_budget ? 1 : 0
  account_id   = var.target_account_id
  name         = "${var.project}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.demo_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"
  cost_filter {
    name   = "TagKeyValue"
    values = [format("user:Project$%s", var.project)]
  }
}

output "demo_budget_name" {
  value       = var.enable_demo_budget ? aws_budgets_budget.demo[0].name : null
  description = "Optional tagged demo's AWS Budgets name."
}
