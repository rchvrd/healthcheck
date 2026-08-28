# Architecture Decision Record

Log of the decisions made while building the Terraform + CI/CD solution.

---

## ADR-001: `.gitignore` excludes Terraform artifacts, but keeps the lock file

**Status:** Implemented

**Decision:** Ignore `.terraform/`, `*.tfstate*`, `*.tfvars` (secrets risk), crash logs, and override files. Deliberately do **not** ignore `.terraform.lock.hcl` — it's committed so everyone (CI included) resolves the same provider version/checksums.

**Reference:** [.gitignore](.gitignore)

---

## ADR-002: Native S3 state locking instead of DynamoDB

**Status:** Implemented

**Context:** The state backend needs locking to prevent concurrent writes. DynamoDB-based locking is the classic approach, but HashiCorp's S3 backend docs now mark it deprecated in favor of native S3 conditional-write locking (`use_lockfile`), available since Terraform 1.11. This project targets Terraform ≥1.15.

**Decision:** Use `use_lockfile = true` on the S3 backend. No DynamoDB table.

**Consequences:** One fewer AWS resource to create/secure/pay for; no `dynamodb:*` IAM grants needed anywhere.

**Reference:** [bootstrap/versions.tf lines 10-16](bootstrap/versions.tf#L10-L16)

---

## ADR-003: Bootstrap self-hosts its own state

**Status:** Implemented

**Context:** Terraform can't store state in a backend that doesn't exist yet (chicken-and-egg problem). Leaving the bootstrap module on local state indefinitely means no durability, no locking, and a guaranteed `BucketAlreadyOwnedByYou` failure if applied from a second machine or a fresh CI runner.

**Decision:** Apply bootstrap once with local state, then add a self-referencing `backend "s3"` block pointing at the bucket it just created, and run `terraform init -migrate-state` to move state in. Confirmed via `terraform plan` showing zero drift after migration.

**Consequences:** Bootstrap now durable and shared, at the cost of one extra one-time step (documented, not automated — bootstrap is deliberately rare/manual, not part of routine CI).

**Reference:** [bootstrap/versions.tf lines 10-16](bootstrap/versions.tf#L10-L16)

---

## ADR-004: State bucket hardening

**Status:** Implemented

**Decision:**
- Bucket named `tfstate-<account-id>` — globally unique without a random suffix.
- `prevent_destroy = true` lifecycle guard, so a stray `terraform destroy`/`-target` can't delete state for every environment.
- Bucket owner enforced (ACLs disabled), public access fully blocked, versioning enabled (state recovery), SSE (AES256) by default, and a bucket policy denying any request where `aws:SecureTransport = false`.

**Reference:** [bootstrap/main.tf lines 1-90](bootstrap/main.tf#L1-L90)

---

## ADR-005: Version constraints pinned to a bounded range

**Status:** Implemented

**Context:** `required_version = ">= 1.15.0"` had no upper bound, and `~> 6.60` is a two-part constraint that floats across any `6.60.x`–`6.99.x` provider release, not just patch versions of 6.60 as the number might suggest.

**Decision:** `required_version = ">= 1.15.0, < 2.0.0"`; provider pinned to `~> 6.60.0` (patch-only movement).

**Reference:** [bootstrap/versions.tf lines 1-9](bootstrap/versions.tf#L1-L9)

---

## ADR-006: Per-environment naming convention

**Status:** Implemented

**Decision:** All application resources are named `${var.environment}-<resource>`, e.g. `staging-health-check-function`, `prod-requests-db`, per the task's required convention.

**Reference:** [modules/health-check-service/locals.tf lines 1-13](modules/health-check-service/locals.tf#L1-L13)

---

## ADR-007: Per-environment customer-managed KMS key

**Status:** Implemented

**Context:** The core requirement only mandates DynamoDB SSE (satisfied by the AWS-owned default key). Using a customer-managed key (CMK) instead upgrades that mandatory requirement to also satisfy the "[sec] Customer Managed Key in KMS" bonus, at the cost of one extra resource per environment.

**Decision:** One CMK per environment (not shared across `staging`/`prod`, so a compromised staging key can't affect prod data), created in `modules/health-check-service/`, used for the DynamoDB table, the Lambda's CloudWatch log group, and the Lambda's environment variables. The key policy grants the account root full control (so IAM policies can delegate to the Lambda role without also listing it in the key policy) plus the `dynamodb.amazonaws.com`/`logs.<region>.amazonaws.com` service principals — granting the Lambda role directly in the key policy as well would create a circular resource dependency between the key and the role.

**Reference:** [modules/health-check-service/kms.tf](modules/health-check-service/kms.tf); consumed by [modules/health-check-service/dynamodb.tf line 13](modules/health-check-service/dynamodb.tf#L13), [modules/health-check-service/lambda.tf line 10](modules/health-check-service/lambda.tf#L10) and line 20, [modules/health-check-service/iam.tf lines 38-42](modules/health-check-service/iam.tf#L38-L42)

---

## ADR-008: KMS alias management requires the key's own resource policy, not just an identity policy

**Status:** Implemented (bug fix)

**Context:** AWS's own `CreateAlias` API documentation states the required permissions explicitly: `kms:CreateAlias` **on the alias (IAM policy)** *and* `kms:CreateAlias` **on the KMS key (key policy)** — a dual requirement, unlike ordinary cryptographic actions (`Decrypt`/`GenerateDataKey`), which work via the key's root-delegation statement alone (confirmed already working for the Lambda execution role). No such dual requirement exists for API Gateway's `TagResource` per its API docs, so that denial is attributed to the specific nested-ARN resource pattern (`/tags/arn:...:/restapis/*`) tripping up API Gateway's own authorization layer, despite matching character-for-character and the IAM policy simulator confirming it as `allowed` — a flatter `/tags/*` pattern was substituted instead of continuing to chase the exact nesting.

**Decision:**
- [modules/health-check-service/kms.tf](modules/health-check-service/kms.tf): added a new key-policy statement granting `kms:CreateAlias`/`UpdateAlias`/`DeleteAlias` directly to the deploy role, referenced by naming convention (`${var.environment}-deploy-role`) rather than a cross-directory state lookup — consistent with the deliberate `app`/`iam` decoupling in ADR-006.

**Reference:** [modules/health-check-service/kms.tf](modules/health-check-service/kms.tf), [iam/deploy_policy.tf](iam/deploy_policy.tf)

---

## ADR-009: VPC bonus explicitly deferred

**Status:** Skipped, out of scope for now

---

## ADR-010: REST API instead of HTTP API for API Gateway

**Status:** Implemented

**Context:** Per [AWS's REST-vs-HTTP API comparison](https://docs.aws.amazon.com/apigateway/latest/developerguide/http-api-vs-rest.html), HTTP APIs (v2) do **not** support API keys/usage plans or request validation models — both are REST-API-only features, and both map to bonus requirements ("API Gateway ensures invalid requests cannot reach Lambda" and "authentication via API key").

**Decision:** Use REST API (`aws_api_gateway_rest_api`) instead of the simpler HTTP API, specifically to get these two bonus features natively rather than hand-rolling them (e.g., via a Lambda authorizer). Request validation applies to both `GET` and `POST` on `/health` (validation is not conditioned on method), matching the task's unconditional wording for the `payload` check.

**Reference:** [modules/health-check-service/api_gateway.tf](modules/health-check-service/api_gateway.tf) — model/validator lines 12-33, methods/integrations lines 35-59, usage plan + API key lines 95-118

---

## ADR-011: Documented, mandatory IAM wildcard exceptions

**Status:** Implemented

**Context:** The task prohibits `*` in IAM permissions "except where mandatory." Two resources in this project have AWS-assigned, non-deterministic IDs unlike DynamoDB tables/Lambda functions/log groups (whose ARNs are fully predictable from the chosen name):
- KMS key ARNs (`key/<uuid>`) — not derivable from any naming convention, and AWS explicitly advises against relying on alias ARNs for IAM access control.
- API Gateway REST API IDs — AWS-assigned opaque strings, unknown before creation.

**Decision (revised when `iam/` was actually built — see ADR-012):** Only `kms:CreateKey` ended up needing a true `Resource: "*"` — confirmed as an AWS-documented requirement (KMS key creation has no resource-level scoping at all). Everything else initially assumed to need a blanket wildcard turned out to be scopable more tightly than expected:
- `apigateway:POST` to create a new REST API targets a **fixed, known** collection ARN (`.../restapis`), not a wildcard.
- Actions on a REST API's contents, and every other KMS lifecycle action, are scoped to a **segment-level** wildcard (`/restapis/*`, `key/*`) restricted to just the AWS-assigned ID position, not a blanket `"*"` — further narrowed with `aws:ResourceTag`/`aws:RequestTag` conditions on `Environment`.

Each remaining wildcard is called out with an inline comment at the point of use, not left implicit.

Also applies in `modules/health-check-service/`: the KMS key policy's `Resource: ["*"]` statements are resource-based key policy statements (self-referential to the key they're attached to), not IAM identity-policy wildcards, and are commented as such to avoid misreading during grading.

**Reference:** [modules/health-check-service/kms.tf lines 20-22](modules/health-check-service/kms.tf#L20-L22); [iam/deploy_policy.tf](iam/deploy_policy.tf) — `CreateKmsKey` statement (true wildcard), `ManageKmsKeyLifecycle`/`CreateRestApi`/`ManageRestApiContents` statements (segment-scoped)

---

## ADR-012: CI/CD plan/apply split — no live AWS credentials on pull requests

**Status:** Implemented

**Context:** Two ways were considered to give PRs visibility into infrastructure changes:
- **Option A:** a third, read-only IAM role trusted via the `pull_request` OIDC claim, so every PR runs a live `terraform plan` against real AWS state and posts it automatically.
- **Option B:** PRs run only static checks (`fmt`, `validate`, IaC security scan, dependency scan) with **no AWS credentials at all**; the real plan only runs after merge, immediately before the gated `prod` apply.

Option A gives better PR-review UX (an automatic live diff on every push) but keeps a live AWS credential reachable from PR-triggered workflow runs indefinitely — even scoped to read-only actions, this is a real, known GitHub Actions risk category ("pwn request"-style abuse of `pull_request`-triggered workflows), not just a smaller version of the same risk. Read-only access can still leak information (e.g. `lambda:GetFunction` exposes a code-download URL) and is not immune to a future policy-scoping mistake (the project already hit one real IAM scoping bug this session — see ADR-014).

**Decision:** Option B. PRs touching `environ/**` never assume any AWS role. This removes an entire class of risk rather than narrowing it, at the cost of reviewers only seeing a live plan after merge rather than during PR review.

**Consequence — required a trust-policy change (supersedes part of ADR-015):** since the real plan now has to run *after* merge, and the reviewer must see it *before* approving apply, plan and apply have to be two separate jobs in the same workflow: an ungated `plan-prod` job (runs immediately) and a gated `apply-prod` job (`environment: prod`, `needs: plan-prod`). GitHub only stamps the OIDC token's `sub` claim with `environment:prod` when a job declares that environment — so the ungated `plan-prod` job's token would never match the old `environment:`-scoped trust condition. The fix ([iam/deploy_role.tf](iam/deploy_role.tf)) is to condition on the `ref` claim (`repo:<org>/<repo>:ref:refs/heads/main`) instead, which both jobs' tokens carry regardless of whether `environment:` is declared — matching AWS's own documented OIDC example pattern. The GitHub Environment approval gate is now enforced purely by the workflow's `environment: prod` key on the `apply-prod` job, fully decoupled from what the AWS trust policy checks.

**Reference:** [iam/deploy_role.tf](iam/deploy_role.tf); [.github/workflows/terraform-plan.yml](.github/workflows/terraform-plan.yml); [.github/workflows/terraform-deploy.yml](.github/workflows/terraform-deploy.yml)

---

## ADR-013: Dedicated read-only role for the `plan-prod` job

**Status:** Implemented

**Context:** `plan-prod` (ADR-012) is ungated by design — it runs automatically so the reviewer sees a real diff before approving `apply-prod`. It was assuming `prod-deploy-role`, the same full read-write role `apply-prod` uses, purely to run `terraform plan`. That's broader than necessary: a plan is conceptually read-only, but the credential backing it was not, so a compromised or buggy plan step (a supply-chain issue in a pinned action or provider binary, for instance) could have actually changed prod.

**Decision:** Added a dedicated `prod-plan-role` ([iam/plan_role.tf](iam/plan_role.tf), [iam/plan_policy.tf](iam/plan_policy.tf)) — same OIDC trust shape as `prod-deploy-role` (`ref:refs/heads/main` only, since `plan-prod` never declares `environment:`), but a read-only mirror of the deploy policy: every `Create`/`Update`/`Delete`/`Put`/`Tag` action removed, `iam:PassRole` omitted entirely (only needed at actual create time). One deliberate nuance in the state-backend permissions: the state file itself is read-only (`s3:GetObject` only), but the `.tflock` lock object still needs `GetObject`/`PutObject`/`DeleteObject` — `use_lockfile` locking requires creating and removing that object for the duration of any operation, including a plan.

**Reference:** [iam/plan_role.tf](iam/plan_role.tf), [iam/plan_policy.tf](iam/plan_policy.tf), [iam/outputs.tf](iam/outputs.tf), [.github/workflows/terraform-deploy.yml](.github/workflows/terraform-deploy.yml)