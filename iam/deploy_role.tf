data "aws_iam_policy_document" "deploy_trust" {
  for_each = local.environments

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

    # Accepts every sub-claim shape this environment's own jobs legitimately present (see
    # adr.md ADR-018) — declaring `environment:` on a job changes its token's sub shape from
    # "ref:refs/heads/main" to "environment:<name>", so a role used by both a gated and an
    # ungated job needs to trust both shapes, not just one.
    #
    # Uses the exact subject-claim prefix from GitHub's OIDC configuration page rather than
    # constructing "repo:org/repo" ourselves, because this repo has immutable subject claims
    # enabled: the real sub claim embeds numeric owner/repo IDs (repo:org@id/repo@id), which
    # aren't derivable from the org/repo names alone (see adr.md ADR-017).
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [for suffix in local.deploy_trust_sub_suffixes[each.key] : "${var.github_oidc_subject_prefix}:${suffix}"]
    }
  }
}

resource "aws_iam_role" "deploy" {
  for_each = local.environments

  name               = "${each.key}-deploy-role"
  assume_role_policy = data.aws_iam_policy_document.deploy_trust[each.key].json
  tags               = merge(local.common_tags, { Environment = each.key })
}

resource "aws_iam_role_policy" "deploy" {
  for_each = local.environments

  name   = "${each.key}-deploy-role-policy"
  role   = aws_iam_role.deploy[each.key].id
  policy = data.aws_iam_policy_document.deploy[each.key].json
}
