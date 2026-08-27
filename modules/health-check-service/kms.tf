# Per-environment customer-managed key: upgrades the mandatory DynamoDB SSE requirement
# to use a CMK instead of the AWS-owned default key, and also covers the Lambda log group
# and function environment variables. See adr.md (ADR-009).
resource "aws_kms_key" "app" {
  description             = "CMK for ${local.name_prefix} health-check service data at rest (DynamoDB, CloudWatch Logs, Lambda env vars)."
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_key_policy.json

  tags = local.common_tags
}

resource "aws_kms_alias" "app" {
  name          = "alias/${local.kms_alias_name}"
  target_key_id = aws_kms_key.app.key_id
}

# Statements below are a key (resource-based) policy, not an IAM identity policy — "resources = [\"*\"]"
# here means "this key", since the policy is inherently scoped to the key it's attached to. It is not
# the kind of IAM wildcard the task's "no wildcards" rule targets (see adr.md ADR-013).
data "aws_iam_policy_document" "kms_key_policy" {
  # Root account keeps administrative control so IAM policies can delegate access to specific
  # roles (e.g. the Lambda execution role) without also listing them here individually.
  statement {
    sid    = "EnableRootAccountAccess"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  # DynamoDB is a service principal, not an IAM principal in this account, so it must be granted
  # directly in the key policy — an IAM policy on the table alone can't authorize it.
  statement {
    sid    = "AllowDynamoDBServiceUsage"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["dynamodb.amazonaws.com"]
    }

    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey",
      "kms:DescribeKey",
      "kms:CreateGrant",
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["dynamodb.${var.aws_region}.amazonaws.com"]
    }
  }

  # CloudWatch Logs is likewise a service principal, needed to encrypt the Lambda log group.
  # Action list matches AWS's documented minimum for this exact use case (see adr.md ADR-014) —
  # kms:Encrypt/kms:ReEncrypt* are required here even though GenerateDataKey alone would suffice
  # for most other services.
  statement {
    sid    = "AllowCloudWatchLogsServiceUsage"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["logs.${var.aws_region}.amazonaws.com"]
    }

    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey",
      "kms:CreateGrant",
    ]
    resources = ["*"]

    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:${local.log_group_name}"]
    }
  }

  # AWS requires kms:CreateAlias/UpdateAlias/DeleteAlias to be granted in *both* the caller's
  # identity policy AND the key's own resource policy (unlike ordinary crypto actions, which
  # work via root-delegated identity policy alone) — see adr.md ADR-022. References the deploy
  # role by naming convention only (matches iam/'s "${env}-deploy-role" pattern), not a live
  # remote-state lookup, consistent with the deliberate decoupling from `iam/` (see ADR-006).
  statement {
    sid    = "AllowDeployRoleAliasManagement"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.environment}-deploy-role"]
    }

    actions   = ["kms:CreateAlias", "kms:UpdateAlias", "kms:DeleteAlias"]
    resources = ["*"]
  }
}
