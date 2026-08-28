# Architecture Decision Record

Log of the decisions made while building the Terraform + CI/CD solution.

---

## ADR-001: `.gitignore` excludes Terraform artifacts, but keeps the lock file

**Status:** Implemented

**Decision:** Ignore `.terraform/`, `*.tfstate*`, `*.tfvars` (secrets risk), crash logs, and override files. Deliberately do **not** ignore `.terraform.lock.hcl` - it's committed so everyone (CI included) resolves the same provider version/checksums.

**Reference:** [.gitignore](.gitignore)

---

## ADR-002: Native S3 state locking instead of DynamoDB

**Status:** Implemented

**Context:** The state backend needs locking to prevent concurrent writes. DynamoDB-based locking is the classic approach, but HashiCorp's S3 backend docs now mark it deprecated in favor of native S3 conditional-write locking (`use_lockfile`), available since Terraform 1.11.

**Decision:** Use `use_lockfile = true` on the S3 backend. No DynamoDB table anywhere in this project - one fewer resource to secure/pay for, and no `dynamodb:*` IAM grants needed for locking.

**Reference:** [bootstrap/versions.tf](bootstrap/versions.tf), [environments/staging/versions.tf](environments/staging/versions.tf), [environments/prod/versions.tf](environments/prod/versions.tf)

---

## ADR-003: Bootstrap self-hosts its own state

**Status:** Implemented

**Context:** Terraform can't store state in a backend that doesn't exist yet. Leaving the bootstrap module on local state indefinitely means no durability, no locking, and a guaranteed `BucketAlreadyOwnedByYou` failure if applied from a second machine or a fresh CI runner.

**Decision:** Apply bootstrap once with local state, then add a self-referencing `backend "s3"` block pointing at the bucket it just created, and migrate state in. Bootstrap is deliberately applied manually and rarely, not part of routine CI.

**Reference:** [bootstrap/versions.tf](bootstrap/versions.tf)

---

## ADR-004: State bucket hardening

**Status:** Implemented

**Decision:**
- Bucket named `tfstate-<account-id>` - globally unique without a random suffix.
- `prevent_destroy = true`, so a stray `terraform destroy`/`-target` can't delete state for every environment.
- Bucket owner enforced (ACLs disabled), public access fully blocked, versioning enabled, SSE (AES256) by default, and a bucket policy denying any request where `aws:SecureTransport = false`.

**Reference:** [bootstrap/main.tf](bootstrap/main.tf)

---

## ADR-005: Version constraints pinned to a bounded range

**Status:** Implemented

**Decision:** `required_version = ">= 1.15.0, < 2.0.0"` everywhere; AWS provider pinned to `~> 6.60.0` (patch-only movement, not `~> 6.60` which floats across minor versions).

**Reference:** [bootstrap/versions.tf](bootstrap/versions.tf)

---

## ADR-006: Per-environment naming convention

**Status:** Implemented

**Decision:** All application resources are named `${var.environment}-<resource>`, e.g. `staging-health-check-function`, `prod-requests-db`.

**Reference:** [modules/health-check-service/locals.tf](modules/health-check-service/locals.tf)

---

## ADR-007: Per-environment customer-managed KMS key

**Status:** Implemented

**Context:** The core requirement only mandates DynamoDB SSE (satisfied by the AWS-owned default key). A customer-managed key (CMK) instead satisfies the "Customer Managed Key in KMS" bonus.

**Decision:** One CMK per environment (not shared, so a compromised staging key can't affect prod data), used for the DynamoDB table, the Lambda's CloudWatch log group, and the Lambda's environment variables. The key policy grants the account root full control (so IAM identity policies can delegate to the Lambda role without also listing it in the key policy) plus the `dynamodb.amazonaws.com`/`logs.<region>.amazonaws.com` service principals directly - granting the Lambda execution role in the key policy too would create a circular resource dependency between the key and the role.

**Reference:** [modules/health-check-service/kms.tf](modules/health-check-service/kms.tf)

---

## ADR-008: KMS alias management requires the key's own resource policy, not just an identity policy

**Status:** Implemented

**Context:** `kms:CreateAlias` is a dual-authorization action per AWS's own docs: it must be granted **both** on the alias via the caller's IAM identity policy **and** on the key itself via its resource (key) policy - unlike ordinary cryptographic actions (`Decrypt`/`GenerateDataKey`), which work via the key's root-delegation statement alone.

**Decision:** The key policy ([modules/health-check-service/kms.tf](modules/health-check-service/kms.tf)) grants `kms:CreateAlias`/`UpdateAlias`/`DeleteAlias` directly to the environment's deploy role, referenced by naming convention (`${var.environment}-deploy-role`) rather than a cross-directory state lookup - consistent with `iam/` and `modules/` being deliberately decoupled (ADR-013). Separately, API Gateway resource tagging uses a flat `/tags/*` resource in the deploy policy rather than the nested `/tags/arn:...:/restapis/*` form - the nested pattern is semantically correct but is not reliably honored by API Gateway's authorization layer.

**Reference:** [modules/health-check-service/kms.tf](modules/health-check-service/kms.tf), [iam/deploy_policy.tf](iam/deploy_policy.tf)

---

## ADR-009: Lambda zip build path is supplied by the caller, not derived internally

**Status:** Implemented

**Context:** `data.archive_file`'s output path needs a stable, predictable location the CI workflow can find after the module runs (for artifact upload/download between jobs - ADR-017). Inside a module, `path.module` resolves to the *module's own* directory, not the caller's, so hardcoding it there would put the zip somewhere the calling environment's workflow doesn't expect.

**Decision:** The module takes `build_output_dir` as a required input variable with no default; each environment root passes its own `path.module` (e.g. `environments/prod/.build`) explicitly.

**Reference:** [modules/health-check-service/variables.tf](modules/health-check-service/variables.tf), [environments/staging/main.tf](environments/staging/main.tf), [environments/prod/main.tf](environments/prod/main.tf)

---

## ADR-010: VPC bonus explicitly deferred

**Status:** Skipped, out of scope for now

---

## ADR-011: REST API instead of HTTP API for API Gateway

**Status:** Implemented

**Context:** Per AWS's REST-vs-HTTP API comparison, HTTP APIs (v2) do **not** support API keys/usage plans or request validation models - both map directly to bonus requirements (invalid requests rejected before reaching Lambda; API-key authentication).

**Decision:** Use REST API (`aws_api_gateway_rest_api`) to get both features natively rather than hand-rolling them (e.g., via a Lambda authorizer). Request validation applies unconditionally to both `GET` and `POST` on `/health`.

**Reference:** [modules/health-check-service/api_gateway.tf](modules/health-check-service/api_gateway.tf)

---

## ADR-012: Documented, mandatory IAM wildcard exceptions

**Status:** Implemented

**Context:** The task prohibits `*` in IAM permissions "except where mandatory." Two resources have AWS-assigned, non-deterministic IDs unlike DynamoDB tables/Lambda functions/log groups (whose ARNs are fully predictable from the chosen name): KMS key ARNs (`key/<uuid>`, and AWS explicitly advises against relying on alias ARNs for access control), and API Gateway REST API IDs.

**Decision:** Only `kms:CreateKey` needs a true `Resource: "*"` - an AWS-documented requirement (key creation has no resource-level scoping at all). Discovery/list-only actions with no resource-level scoping available (`logs:DescribeLogGroups`, `kms:ListAliases`) are each isolated into their own statement rather than folded into a resource-scoped one. Everything else is scoped more tightly than a blanket wildcard: `apigateway:POST` to create a REST API targets a fixed, known collection ARN (`.../restapis`); actions on a REST API's contents and KMS lifecycle actions use a segment-level wildcard (`/restapis/*`, `key/*`) restricted to just the AWS-assigned ID position, further narrowed with `aws:ResourceTag`/`aws:RequestTag` conditions on `Environment`. Each wildcard is commented inline at its point of use. The KMS key policy's own `Resource: ["*"]` statements are resource-based (self-referential to the key they're attached to), not IAM identity-policy wildcards - commented as such to avoid misreading.

**Reference:** [modules/health-check-service/kms.tf](modules/health-check-service/kms.tf), [iam/deploy_policy.tf](iam/deploy_policy.tf), [iam/plan_policy.tf](iam/plan_policy.tf)

---

## ADR-013: Dedicated `iam/` root module for CI/CD identity

**Status:** Implemented

**Context:** Three homes were considered for the GitHub OIDC provider and deploy roles: inside an environment root (circular - the first apply has no role to assume yet, and the OIDC provider is an account-wide singleton that can't be declared in two environment states), inside `bootstrap/` (works, but mixes a resource that churns with IAM-policy iteration into the already locked-down, `prevent_destroy`d state-bucket bootstrap), or a standalone root module.

**Decision:** Standalone `iam/` directory, applied manually and independently of `bootstrap/` and `environments/`. Holds the OIDC provider and every CI-facing role (deploy roles, the read-only plan role). Actual AWS resource names/ARNs are determined by each resource's own `name`/tag attributes, not by which Terraform root manages them - so `iam/`'s resource-scoped permissions stay valid regardless of how `modules/`/`environments/` are structured internally.

**Reference:** [iam/](iam/)

---

## ADR-014: Deploy-role design

**Status:** Implemented

**Decision:**
- **No `thumbprint_list`** on the GitHub OIDC provider. Per current `aws_iam_openid_connect_provider` docs, AWS validates GitHub's provider against its own trusted root CA library and ignores any configured thumbprint - hardcoding one would be dead config that could break deployments if GitHub ever rotated it.
- **One role per environment** (`staging-deploy-role`, `prod-deploy-role`), each restricted to that environment's own resource ARNs.
- **`iam:PassRole` restricted** to the one Lambda execution role ARN, with an `iam:PassedToService = lambda.amazonaws.com` condition - an unscoped PassRole is one of the most common IAM privilege-escalation footguns.
- **State backend access scoped by prefix**: each deploy role can only `ListBucket` (conditioned on `s3:prefix`) and read/write/delete objects under its own `environments/<env>/*` key.
- **OIDC subject claim uses GitHub's immutable format** (`repo:<org>@<org-id>/<repo>@<repo-id>:...`), not the plain `org/repo` form - the numeric org/repo IDs aren't derivable from the names, so `github_oidc_subject_prefix` is set verbatim from GitHub's own OIDC configuration page (Settings → Actions → General) rather than reconstructed.
- **Trust condition matches only the exact sub-claim shape each role's own jobs present.** Declaring `environment:` on a job fully replaces the branch-ref shape with an environment shape - it does not add to it. Since `deploy-staging` and `apply-prod` both declare an `environment:`, their roles trust only `environment:staging`/`environment:prod` respectively; the branch-ref shape is never granted where no job would ever present it. (The separate `plan-prod` job, which never declares an environment, is covered by its own role - ADR-016 - trusting `ref:refs/heads/main` only.)

**Reference:** [iam/oidc.tf](iam/oidc.tf), [iam/deploy_role.tf](iam/deploy_role.tf), [iam/deploy_policy.tf](iam/deploy_policy.tf), [iam/locals.tf](iam/locals.tf), [iam/variables.tf](iam/variables.tf)

---

## ADR-015: CI/CD plan/apply split - no live AWS credentials on pull requests

**Status:** Implemented

**Context:** Two options were considered for giving PRs visibility into infrastructure changes: (A) a read-only role trusted via the `pull_request` OIDC claim, running a live plan on every PR; (B) PRs run only static checks (`fmt`, `validate`, IaC security scan, dependency scan) with no AWS credentials at all, and the real plan runs after merge, immediately before the gated prod apply.

Option A gives better PR-review UX but keeps a live AWS credential reachable from PR-triggered workflow runs indefinitely - even read-only, this is a known GitHub Actions risk category ("pwn request"-style abuse of `pull_request`-triggered workflows), and read-only access can still leak information (e.g. `lambda:GetFunction` exposes a code-download URL).

**Decision:** Option B. PRs touching `environments/**`/`modules/**` never assume any AWS role. Since the real plan now has to run after merge but must be reviewable before prod is touched, plan and apply are two separate jobs: an ungated `plan-prod` job (runs immediately, posts the diff) and a gated `apply-prod` job (`environment: prod`, `needs: plan-prod`).

**Reference:** [.github/workflows/terraform-plan.yml](.github/workflows/terraform-plan.yml), [.github/workflows/terraform-deploy.yml](.github/workflows/terraform-deploy.yml)

---

## ADR-016: Dedicated read-only role for the `plan-prod` job

**Status:** Implemented

**Context:** `plan-prod` is ungated by design (ADR-015) - it runs automatically so the reviewer sees a real diff before approving `apply-prod`. Using the same full read-write `prod-deploy-role` purely to run `terraform plan` is broader than necessary: a plan is conceptually read-only, but the credential backing it was not, so a compromised or buggy plan step (e.g. a supply-chain issue in a pinned action or provider binary) could actually change prod.

**Decision:** A dedicated `prod-plan-role` - trust scoped to `ref:refs/heads/main` only (the only shape `plan-prod`'s token ever carries, since it never declares an `environment:`) - backed by a read-only mirror of the deploy policy: every `Create`/`Update`/`Delete`/`Put`/`Tag` action removed, `iam:PassRole` omitted entirely. One deliberate nuance in the state-backend permissions: the state file itself is read-only (`s3:GetObject` only), but the `.tflock` lock object still needs `GetObject`/`PutObject`/`DeleteObject` - native S3 locking requires creating and removing that object for the duration of any operation, including a plan.

**Reference:** [iam/plan_role.tf](iam/plan_role.tf), [iam/plan_policy.tf](iam/plan_policy.tf), [iam/outputs.tf](iam/outputs.tf), [.github/workflows/terraform-deploy.yml](.github/workflows/terraform-deploy.yml)

---

## ADR-017: Cross-job artifact passing for the split plan/apply pipeline

**Status:** Implemented

**Context:** `plan-prod` and `apply-prod` are deliberately separate jobs (ADR-015), so each gets its own fresh runner. `data.archive_file` builds the Lambda deployment zip locally at plan time; the saved `tfplan` file only records that file's path and hash, not its bytes - so `apply-prod` needs the actual zip transferred alongside the plan, not just a reference to where it used to be. Separately, `actions/upload-artifact` excludes hidden (dot-prefixed) files/directories by default, "to avoid unintentionally uploading sensitive information" - and the build output lives under `.build/`.

**Decision:** `plan-prod`'s artifact upload includes both `environments/prod/tfplan` and `environments/prod/.build/`, with `include-hidden-files: true` explicitly set. `apply-prod` downloads this artifact before running `terraform apply tfplan`.

**Reference:** [.github/workflows/terraform-deploy.yml](.github/workflows/terraform-deploy.yml)

---

## ADR-018: Manual `workflow_dispatch` trigger on the deploy workflow

**Status:** Implemented

**Context:** `terraform-deploy.yml` triggers on push to `main` filtered to `paths: ["environments/**", "modules/**"]`. A fix to the workflow file itself falls outside that filter, so it can't be exercised by a normal push, and GitHub's "re-run failed jobs" always reuses the workflow-file version pinned to the original run, not the latest on the branch.

**Decision:** Added `workflow_dispatch: {}` as an additional trigger, usable to re-run the pipeline against the current `main` regardless of path filters, and generally useful as a manual "redeploy" button. A dispatched run still carries a `ref: refs/heads/main` claim, so the existing branch-based trust conditions apply unchanged.

**Reference:** [.github/workflows/terraform-deploy.yml](.github/workflows/terraform-deploy.yml)

---

## ADR-019: Security scan scope limited to what the pipeline actually deploys

**Status:** Implemented

**Context:** `bootstrap/` and `iam/` are deliberately applied manually, out-of-band from this CI/CD pipeline (ADR-013) - this pipeline only ever deploys `environments/**` and the module(s) it calls. Scanning the whole repo would gate this pipeline's pass/fail on findings in infrastructure the pipeline itself never touches or could remediate.

**Decision:** Trivy's `scan-ref` is `environments` (which also resolves and scans the local `modules/health-check-service` reference it calls, the same way `terraform validate` does), not the whole repo. The repo-wide `terraform fmt -check -recursive` check is unaffected by this scoping - formatting hygiene has no deploy-scope implications.

**Reference:** [.github/workflows/terraform-plan.yml](.github/workflows/terraform-plan.yml), [.github/workflows/terraform-deploy.yml](.github/workflows/terraform-deploy.yml)
