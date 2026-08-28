data "aws_caller_identity" "current" {}

locals {
  environments   = toset(var.environments)
  tfstate_bucket = "tfstate-${data.aws_caller_identity.current.account_id}"

  # The OIDC sub-claim shape each deploy role's job actually presents. deploy-staging declares
  # `environment: staging` and apply-prod declares `environment: prod`, and declaring an
  # environment replaces the branch-ref shape with the environment shape entirely (see adr.md
  # ADR-018) — so only the environment-based shape is ever presented here. plan-prod is the only
  # ungated, ref-shaped job, and it now trusts the separate prod-plan-role (plan_role.tf) instead.
  deploy_trust_sub_suffixes = {
    staging = ["environment:staging"]
    prod    = ["environment:prod"]
  }

  common_tags = {
    Project   = "serverless-health-check"
    ManagedBy = "Terraform"
    Purpose   = "ci-cd-identity"
  }
}
