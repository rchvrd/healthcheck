data "aws_caller_identity" "current" {}

locals {
  environments   = toset(var.environments)
  tfstate_bucket = "tfstate-${data.aws_caller_identity.current.account_id}"

  # Every OIDC sub-claim *shape* each environment's own workflow jobs can legitimately present.
  # Both environments accept the branch-based shape (ungated jobs: deploy-staging, plan-prod).
  # prod additionally accepts the environment-based shape, since apply-prod deliberately declares
  # `environment: prod` to get the approval gate, which changes its token's sub claim shape (see
  # adr.md ADR-018).
  deploy_trust_sub_suffixes = {
    staging = ["ref:refs/heads/main", "environment:staging"]
    prod    = ["ref:refs/heads/main", "environment:prod"]
  }

  common_tags = {
    Project   = "serverless-health-check"
    ManagedBy = "Terraform"
    Purpose   = "ci-cd-identity"
  }
}
