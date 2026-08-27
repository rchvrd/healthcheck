variable "environment" {
  description = "Deployment environment. Drives the env-resourcename naming convention."
  type        = string

  validation {
    condition     = contains(["staging", "prod"], var.environment)
    error_message = "environment must be either \"staging\" or \"prod\"."
  }
}

variable "aws_region" {
  description = "AWS region to deploy the health-check service into."
  type        = string
}

variable "log_retention_in_days" {
  description = "CloudWatch Logs retention for the Lambda function's log group."
  type        = number
  default     = 30
}

variable "throttling_rate_limit" {
  description = "Steady-state request rate limit (requests/second) applied to the /health endpoint."
  type        = number
}

variable "throttling_burst_limit" {
  description = "Burst request limit applied to the /health endpoint."
  type        = number
}

variable "usage_plan_quota_limit" {
  description = "Maximum number of requests allowed per quota period for the issued API key."
  type        = number
}

variable "usage_plan_quota_period" {
  description = "Usage plan quota period unit: DAY, WEEK, or MONTH."
  type        = string
  default     = "DAY"
}

variable "build_output_dir" {
  description = "Directory the Lambda deployment zip is written to. Set by the calling root so it controls where the artifact lands (e.g. keeping it under the CI-facing app/ directory), without this module needing to know about CI concerns."
  type        = string
}
