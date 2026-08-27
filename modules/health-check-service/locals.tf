locals {
  name_prefix      = var.environment
  table_name       = "${local.name_prefix}-requests-db"
  function_name    = "${local.name_prefix}-health-check-function"
  lambda_role_name = "${local.name_prefix}-health-check-lambda-role"
  api_name         = "${local.name_prefix}-health-check-api"
  kms_alias_name   = "${local.name_prefix}-health-check-key"
  log_group_name   = "/aws/lambda/${local.function_name}"

  common_tags = {
    Environment = var.environment
    Project     = "serverless-health-check"
    ManagedBy   = "Terraform"
  }
}

data "aws_caller_identity" "current" {}
