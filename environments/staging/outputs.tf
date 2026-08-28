output "api_invoke_url" {
  description = "Base invoke URL for the /health endpoint."
  value       = module.health_check_service.api_invoke_url
}

output "dynamodb_table_name" {
  description = "Name of the DynamoDB table storing request records."
  value       = module.health_check_service.dynamodb_table_name
}

output "lambda_function_name" {
  description = "Name of the health-check Lambda function."
  value       = module.health_check_service.lambda_function_name
}

output "kms_key_arn" {
  description = "ARN of the customer-managed KMS key used for this environment."
  value       = module.health_check_service.kms_key_arn
}

output "api_key_value" {
  description = "API key required in the x-api-key header when calling /health."
  value       = module.health_check_service.api_key_value
  sensitive   = true
}
