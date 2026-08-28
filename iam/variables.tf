variable "github_oidc_subject_prefix" {
  description = "Exact subject-claim prefix for this repo, copied verbatim from GitHub's OIDC configuration page (Settings > Actions > General > OIDC configuration > Subject claim). This repo uses GitHub's immutable subject claim, so the prefix embeds numeric owner/repo IDs, e.g. \"repo:rchvrd@22964040/hmwrk@1345355652\", not just plain org/repo names."
  type        = string
}

variable "aws_region" {
  description = "AWS region the deploy roles operate in."
  type        = string
  default     = "eu-north-1"
}

variable "environments" {
  description = "Environments to create a dedicated deploy role for."
  type        = list(string)
  default     = ["staging", "prod"]
}
