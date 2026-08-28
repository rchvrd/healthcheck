# Least-privilege policy for each environment's deploy role. Resources are scoped to an exact
# ARN wherever the name is predictable (DynamoDB, Lambda, the Lambda execution role, its log
# group). Two services have AWS-assigned IDs that don't exist until created (KMS keys, API
# Gateway REST APIs) — see adr.md ADR-013/ADR-015 for why those use the tightest scoping actually
# achievable rather than a blanket "*".
data "aws_iam_policy_document" "deploy" {
  for_each = local.environments

  statement {
    sid    = "ManageDynamoDbTable"
    effect = "Allow"
    actions = [
      "dynamodb:CreateTable",
      "dynamodb:DeleteTable",
      "dynamodb:DescribeTable",
      "dynamodb:DescribeContinuousBackups",
      "dynamodb:DescribeTimeToLive",
      "dynamodb:UpdateTable",
      "dynamodb:TagResource",
      "dynamodb:UntagResource",
      "dynamodb:ListTagsOfResource",
    ]
    resources = [
      "arn:aws:dynamodb:${var.aws_region}:${data.aws_caller_identity.current.account_id}:table/${each.key}-requests-db",
    ]
  }

  statement {
    sid    = "ManageLambdaExecutionRole"
    effect = "Allow"
    actions = [
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:GetRole",
      "iam:UpdateRole",
      "iam:UpdateAssumeRolePolicy",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:PutRolePolicy",
      "iam:GetRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
    ]
    resources = [
      "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${each.key}-health-check-lambda-role",
    ]
  }

  # PassRole is dangerous when unscoped; restricted to this one role, and only when it's being
  # handed to the Lambda service specifically (not to any other AWS service).
  statement {
    sid       = "PassLambdaExecutionRoleToLambda"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${each.key}-health-check-lambda-role"]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["lambda.amazonaws.com"]
    }
  }

  statement {
    sid    = "ManageLambdaFunction"
    effect = "Allow"
    actions = [
      "lambda:CreateFunction",
      "lambda:DeleteFunction",
      "lambda:GetFunction",
      "lambda:GetFunctionConfiguration",
      "lambda:UpdateFunctionCode",
      "lambda:UpdateFunctionConfiguration",
      "lambda:ListVersionsByFunction",
      "lambda:GetFunctionCodeSigningConfig",
      "lambda:TagResource",
      "lambda:UntagResource",
      "lambda:ListTags",
      "lambda:AddPermission",
      "lambda:RemovePermission",
      "lambda:GetPolicy",
    ]
    resources = [
      "arn:aws:lambda:${var.aws_region}:${data.aws_caller_identity.current.account_id}:function:${each.key}-health-check-function",
    ]
  }

  statement {
    sid    = "ManageLambdaLogGroup"
    effect = "Allow"
    actions = [
      "logs:CreateLogGroup",
      "logs:DeleteLogGroup",
      "logs:PutRetentionPolicy",
      "logs:TagResource",
      "logs:UntagResource",
      "logs:ListTagsForResource",
      "logs:AssociateKmsKey",
    ]
    # Group-level actions (tagging in particular) address the bare group ARN, while
    # CreateLogStream/PutLogEvents (granted to the *Lambda* role, not this one, in app/iam.tf)
    # need the ":*" suffix for streams within the group — both forms are included here since
    # different CloudWatch Logs actions are inconsistent about which one they expect.
    resources = [
      "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/${each.key}-health-check-function",
      "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/${each.key}-health-check-function:*",
    ]
  }

  # logs:DescribeLogGroups is a list-style operation (it discovers whether the log group exists
  # by name prefix, rather than acting on one already-known ARN), so AWS doesn't support scoping
  # it to one specific log group name the way Create/Put/Tag actions above are scoped. Restricted
  # to this account/region rather than a blanket "*".
  statement {
    sid       = "ListLogGroups"
    effect    = "Allow"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:*"]
  }

  # kms:CreateKey has no resource-level scoping in AWS's IAM model — this is the one true,
  # AWS-documented mandatory wildcard in this policy (adr.md ADR-013). The RequestTag condition
  # at least ensures newly created keys are tagged for this environment.
  statement {
    sid       = "CreateKmsKey"
    effect    = "Allow"
    actions   = ["kms:CreateKey"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Environment"
      values   = [each.key]
    }
  }

  # Every other KMS action scoped to the key itself is restricted to "any key in this
  # account/region" (tighter than "*") plus a resource-tag condition, since the key's ID isn't
  # known until CreateKey runs. kms:CreateGrant/RevokeGrant/ListGrants are what let the *calling
  # identity* (this role) authorize the DynamoDB service to actually use the key — separate from,
  # and in addition to, the service-principal statement already granted in the key's own resource
  # policy (app/kms.tf).
  statement {
    sid    = "ManageKmsKeyLifecycle"
    effect = "Allow"
    actions = [
      "kms:DescribeKey",
      "kms:GetKeyPolicy",
      "kms:PutKeyPolicy",
      "kms:GetKeyRotationStatus",
      "kms:EnableKeyRotation",
      "kms:ScheduleKeyDeletion",
      "kms:CancelKeyDeletion",
      "kms:TagResource",
      "kms:UntagResource",
      "kms:ListResourceTags",
      "kms:CreateGrant",
      "kms:RevokeGrant",
      "kms:ListGrants",
      "kms:Encrypt",
    ]
    resources = ["arn:aws:kms:${var.aws_region}:${data.aws_caller_identity.current.account_id}:key/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Environment"
      values   = [each.key]
    }
  }

  # kms:ListAliases is another list-style operation, like logs:DescribeLogGroups above — AWS's
  # own error output names the resource as literally "*", confirming it doesn't support scoping
  # to one alias the way CreateAlias/DeleteAlias do.
  statement {
    sid       = "ListKmsAliases"
    effect    = "Allow"
    actions   = ["kms:ListAliases"]
    resources = ["*"]
  }

  # Alias actions target an *alias* ARN, a different KMS resource type than the key itself, so
  # they need their own resources list rather than sharing the key/* one above — aliases aren't
  # taggable, so the ResourceTag condition doesn't apply here.
  statement {
    sid    = "ManageKmsAlias"
    effect = "Allow"
    actions = [
      "kms:CreateAlias",
      "kms:DeleteAlias",
      "kms:UpdateAlias",
    ]
    resources = ["arn:aws:kms:${var.aws_region}:${data.aws_caller_identity.current.account_id}:alias/${each.key}-health-check-key"]
  }

  # The REST API collection endpoint is fixed and known in advance — no wildcard needed here at all.
  statement {
    sid       = "CreateRestApi"
    effect    = "Allow"
    actions   = ["apigateway:POST"]
    resources = ["arn:aws:apigateway:${var.aws_region}::/restapis"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Environment"
      values   = [each.key]
    }
  }

  # /restapis/* wildcards only the AWS-assigned API-id segment (unknowable in advance from this
  # role's static policy), not the whole apigateway action namespace.
  statement {
    sid    = "ManageRestApiContents"
    effect = "Allow"
    actions = [
      "apigateway:GET",
      "apigateway:POST",
      "apigateway:PUT",
      "apigateway:PATCH",
      "apigateway:DELETE",
    ]
    resources = ["arn:aws:apigateway:${var.aws_region}::/restapis/*"]
  }

  statement {
    sid    = "ManageUsagePlansAndApiKeys"
    effect = "Allow"
    actions = [
      "apigateway:GET",
      "apigateway:POST",
      "apigateway:PUT",
      "apigateway:PATCH",
      "apigateway:DELETE",
    ]
    resources = [
      "arn:aws:apigateway:${var.aws_region}::/usageplans",
      "arn:aws:apigateway:${var.aws_region}::/usageplans/*",
      "arn:aws:apigateway:${var.aws_region}::/apikeys",
      "arn:aws:apigateway:${var.aws_region}::/apikeys/*",
    ]
  }

  # Tagging is a separate ARN namespace (/tags/<url-encoded target arn>) from the resources being
  # tagged, so it needs its own statement rather than being covered by the /restapis/* or
  # /apikeys/* grants above. Uses a flat /tags/* wildcard rather than nesting the exact target ARN
  # pattern — the nested form (/tags/arn:...:/restapis/*) matched the denied resource in AWS's own
  # error output character-for-character and the IAM policy simulator confirmed it as allowed, yet
  # the live API Gateway calls still denied it across multiple attempts (see adr.md ADR-022) — a
  # simpler, flatter pattern avoids whatever is tripping up API Gateway's own authorization layer.
  statement {
    sid    = "TagApiGatewayResources"
    effect = "Allow"
    actions = [
      "apigateway:GET",
      "apigateway:PUT",
      "apigateway:DELETE",
    ]
    resources = ["arn:aws:apigateway:${var.aws_region}::/tags/*"]
  }

  # Terraform state backend access, scoped to only this environment's own key prefix.
  statement {
    sid       = "ListStateBucketPrefix"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.tfstate_bucket}"]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["environments/${each.key}/*"]
    }
  }

  statement {
    sid    = "ReadWriteStateAndLock"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
    ]
    resources = ["arn:aws:s3:::${local.tfstate_bucket}/environments/${each.key}/*"]
  }
}
