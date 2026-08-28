# Read-only role for the ungated `plan-prod` job. Without this, plan-prod would need to assume
# the full read-write prod-deploy-role just to compute a diff - meaning a compromised or buggy
# plan step (e.g. a supply-chain issue in a pinned action or provider binary) could actually
# change prod, even though planning is conceptually read-only. This role can't create, update, or
# delete anything; apply-prod (environment-gated) keeps the write-capable role.
data "aws_iam_policy_document" "prod_plan_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # plan-prod never declares `environment:`, so its token is always ref-shaped - unlike
    # prod-deploy-role, this trust never needs to also accept the environment:prod shape.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${var.github_oidc_subject_prefix}:ref:refs/heads/main"]
    }
  }
}

resource "aws_iam_role" "prod_plan" {
  name               = "prod-plan-role"
  assume_role_policy = data.aws_iam_policy_document.prod_plan_trust.json
  tags               = merge(local.common_tags, { Environment = "prod" })
}

resource "aws_iam_role_policy" "prod_plan" {
  name   = "prod-plan-role-policy"
  role   = aws_iam_role.prod_plan.id
  policy = data.aws_iam_policy_document.prod_plan.json
}
