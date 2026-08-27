resource "aws_api_gateway_rest_api" "health_check" {
  name = local.api_name
  tags = local.common_tags
}

resource "aws_api_gateway_resource" "health" {
  rest_api_id = aws_api_gateway_rest_api.health_check.id
  parent_id   = aws_api_gateway_rest_api.health_check.root_resource_id
  path_part   = "health"
}

# Rejects requests missing a "payload" key in the body before they ever reach Lambda.
resource "aws_api_gateway_model" "health_check_request" {
  rest_api_id  = aws_api_gateway_rest_api.health_check.id
  name         = "HealthCheckRequest"
  content_type = "application/json"

  schema = jsonencode({
    "$schema" = "http://json-schema.org/draft-04/schema#"
    title     = "HealthCheckRequest"
    type      = "object"
    required  = ["payload"]
    properties = {
      payload = {}
    }
  })
}

resource "aws_api_gateway_request_validator" "body" {
  name                        = "${local.name_prefix}-validate-body"
  rest_api_id                 = aws_api_gateway_rest_api.health_check.id
  validate_request_body       = true
  validate_request_parameters = false
}

resource "aws_api_gateway_method" "health" {
  for_each = toset(["GET", "POST"])

  rest_api_id          = aws_api_gateway_rest_api.health_check.id
  resource_id          = aws_api_gateway_resource.health.id
  http_method          = each.value
  authorization        = "NONE"
  api_key_required     = true
  request_validator_id = aws_api_gateway_request_validator.body.id

  request_models = {
    "application/json" = aws_api_gateway_model.health_check_request.name
  }
}

resource "aws_api_gateway_integration" "health" {
  for_each = aws_api_gateway_method.health

  rest_api_id             = aws_api_gateway_rest_api.health_check.id
  resource_id             = aws_api_gateway_resource.health.id
  http_method             = each.value.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.health_check.invoke_arn
}

resource "aws_api_gateway_deployment" "health_check" {
  rest_api_id = aws_api_gateway_rest_api.health_check.id

  triggers = {
    redeployment = sha1(jsonencode({
      resource     = aws_api_gateway_resource.health.id
      methods      = { for k, m in aws_api_gateway_method.health : k => m.id }
      integrations = { for k, i in aws_api_gateway_integration.health : k => i.id }
    }))
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [aws_api_gateway_integration.health]
}

resource "aws_api_gateway_stage" "env" {
  deployment_id = aws_api_gateway_deployment.health_check.id
  rest_api_id   = aws_api_gateway_rest_api.health_check.id
  stage_name    = var.environment

  tags = local.common_tags
}

# Stage-level throttling as a floor; per-client limits are also enforced via the usage plan below.
resource "aws_api_gateway_method_settings" "throttle" {
  rest_api_id = aws_api_gateway_rest_api.health_check.id
  stage_name  = aws_api_gateway_stage.env.stage_name
  method_path = "*/*"

  settings {
    throttling_rate_limit  = var.throttling_rate_limit
    throttling_burst_limit = var.throttling_burst_limit
  }
}

resource "aws_api_gateway_usage_plan" "health_check" {
  name = "${local.name_prefix}-health-check-usage-plan"

  api_stages {
    api_id = aws_api_gateway_rest_api.health_check.id
    stage  = aws_api_gateway_stage.env.stage_name
  }

  throttle_settings {
    rate_limit  = var.throttling_rate_limit
    burst_limit = var.throttling_burst_limit
  }

  quota_settings {
    limit  = var.usage_plan_quota_limit
    period = var.usage_plan_quota_period
  }

  tags = local.common_tags
}

resource "aws_api_gateway_api_key" "health_check" {
  name    = "${local.name_prefix}-health-check-api-key"
  enabled = true

  tags = local.common_tags
}

resource "aws_api_gateway_usage_plan_key" "health_check" {
  key_id        = aws_api_gateway_api_key.health_check.id
  key_type      = "API_KEY"
  usage_plan_id = aws_api_gateway_usage_plan.health_check.id
}

resource "aws_lambda_permission" "apigw" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.health_check.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.health_check.execution_arn}/*/*/health"
}
