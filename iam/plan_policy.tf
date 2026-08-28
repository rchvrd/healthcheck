# Read-only mirror of prod's statements in deploy_policy.tf - enough for `terraform plan` to
# refresh state and compute a diff, with every Create/Update/Delete/Put/Tag action removed.
# PassRole is omitted entirely: it's only ever needed at actual create/apply time.
data "aws_iam_policy_document" "prod_plan" {
  statement {
    sid    = "ReadDynamoDbTable"
    effect = "Allow"
    actions = [
      "dynamodb:DescribeTable",
      "dynamodb:DescribeContinuousBackups",
      "dynamodb:DescribeTimeToLive",
      "dynamodb:ListTagsOfResource",
    ]
    resources = [
      "arn:aws:dynamodb:${var.aws_region}:${data.aws_caller_identity.current.account_id}:table/prod-requests-db",
    ]
  }

  statement {
    sid    = "ReadLambdaExecutionRole"
    effect = "Allow"
    actions = [
      "iam:GetRole",
      "iam:GetRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
    ]
    resources = [
      "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/prod-health-check-lambda-role",
    ]
  }

  statement {
    sid    = "ReadLambdaFunction"
    effect = "Allow"
    actions = [
      "lambda:GetFunction",
      "lambda:GetFunctionConfiguration",
      "lambda:ListVersionsByFunction",
      "lambda:GetFunctionCodeSigningConfig",
      "lambda:ListTags",
      "lambda:GetPolicy",
    ]
    resources = [
      "arn:aws:lambda:${var.aws_region}:${data.aws_caller_identity.current.account_id}:function:prod-health-check-function",
    ]
  }

  statement {
    sid     = "ReadLambdaLogGroupTags"
    effect  = "Allow"
    actions = ["logs:ListTagsForResource"]
    resources = [
      "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/prod-health-check-function",
      "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/prod-health-check-function:*",
    ]
  }

  statement {
    sid       = "ListLogGroups"
    effect    = "Allow"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:*"]
  }

  statement {
    sid    = "ReadKmsKey"
    effect = "Allow"
    actions = [
      "kms:DescribeKey",
      "kms:GetKeyPolicy",
      "kms:GetKeyRotationStatus",
      "kms:ListResourceTags",
      "kms:ListGrants",
    ]
    resources = ["arn:aws:kms:${var.aws_region}:${data.aws_caller_identity.current.account_id}:key/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Environment"
      values   = ["prod"]
    }
  }

  statement {
    sid       = "ListKmsAliases"
    effect    = "Allow"
    actions   = ["kms:ListAliases"]
    resources = ["*"]
  }

  statement {
    sid     = "ReadApiGateway"
    effect  = "Allow"
    actions = ["apigateway:GET"]
    resources = [
      "arn:aws:apigateway:${var.aws_region}::/restapis/*",
      "arn:aws:apigateway:${var.aws_region}::/usageplans",
      "arn:aws:apigateway:${var.aws_region}::/usageplans/*",
      "arn:aws:apigateway:${var.aws_region}::/apikeys",
      "arn:aws:apigateway:${var.aws_region}::/apikeys/*",
      "arn:aws:apigateway:${var.aws_region}::/tags/*",
    ]
  }

  statement {
    sid       = "ListStateBucketPrefix"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.tfstate_bucket}"]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["environments/prod/*"]
    }
  }

  # State file itself: read-only, unlike the write-capable deploy role.
  statement {
    sid       = "ReadState"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["arn:aws:s3:::${local.tfstate_bucket}/environments/prod/terraform.tfstate"]
  }

  # Lock file: still needs read/write/delete even for a "read-only" plan - use_lockfile-based
  # locking works by creating and removing a `<key>.tflock` object for the duration of the
  # operation, regardless of whether the operation itself changes anything.
  statement {
    sid       = "ReadWriteLockFile"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["arn:aws:s3:::${local.tfstate_bucket}/environments/prod/terraform.tfstate.tflock"]
  }
}
