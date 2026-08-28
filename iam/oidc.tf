# thumbprint_list intentionally omitted: AWS validates GitHub's OIDC provider against its own
# trusted root CA library rather than a configured thumbprint (see adr.md ADR-015). Hardcoding
# one would be dead config, and GitHub's has rotated in the past.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]

  tags = local.common_tags
}
