module "health_check_service" {
  source = "../../modules/health-check-service"

  environment             = var.environment
  aws_region              = var.aws_region
  log_retention_in_days   = var.log_retention_in_days
  throttling_rate_limit   = var.throttling_rate_limit
  throttling_burst_limit  = var.throttling_burst_limit
  usage_plan_quota_limit  = var.usage_plan_quota_limit
  usage_plan_quota_period = var.usage_plan_quota_period
  # Keeps the Lambda zip under this environment's own directory (this root's own path.module).
  build_output_dir = "${path.module}/.build"
}
