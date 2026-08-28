output "api_invoke_url" {
  description = "Base invoke URL for the /health endpoint."
  value       = "${aws_api_gateway_stage.env.invoke_url}/health"
}

output "dynamodb_table_name" {
  description = "Name of the DynamoDB table storing request records."
  value       = aws_dynamodb_table.requests.name
}

output "lambda_function_name" {
  description = "Name of the health-check Lambda function."
  value       = aws_lambda_function.health_check.function_name
}

output "kms_key_arn" {
  description = "ARN of the customer-managed KMS key used for this environment."
  value       = aws_kms_key.app.arn
}

output "api_key_value" {
  description = "API key required in the x-api-key header when calling /health."
  value       = aws_api_gateway_api_key.health_check.value
  sensitive   = true
}
