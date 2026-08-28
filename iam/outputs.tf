output "oidc_provider_arn" {
  description = "ARN of the GitHub Actions OIDC provider."
  value       = aws_iam_openid_connect_provider.github.arn
}

output "deploy_role_arns" {
  description = "Map of environment -> deploy role ARN, for use in GitHub Actions workflow configuration."
  value       = { for env, role in aws_iam_role.deploy : env => role.arn }
}

output "prod_plan_role_arn" {
  description = "ARN of the read-only role used by the ungated plan-prod job."
  value       = aws_iam_role.prod_plan.arn
}
