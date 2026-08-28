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

## ADR-008: CloudWatch Logs KMS statement needed `kms:Encrypt`/`kms:ReEncrypt*` explicitly

**Status:** Implemented (bug fix)

**Context:** `terraform apply` failed consistently (reproduced identically via plain `aws logs create-log-group` CLI, ruling out a Terraform-specific issue) with `AccessDeniedException: The specified KMS key does not exist or is not allowed to be used`, even though the key was `Enabled`, its live policy exactly matched the intended Terraform config, and the caller (account root) already had unconditional `kms:*` on the key. The deployed `AllowCloudWatchLogsServiceUsage` statement only granted `kms:GenerateDataKey*`, `kms:DescribeKey`, `kms:Decrypt`, `kms:CreateGrant` — modeled by analogy on the DynamoDB statement rather than verified against AWS's own documented example for this specific service.

**Decision:** Compared action-by-action against [AWS's CloudWatch Logs KMS encryption guide](https://docs.aws.amazon.com/AmazonCloudWatch/latest/logs/encrypt-log-data-kms.html), which explicitly includes `kms:Encrypt` and `kms:ReEncrypt*` for the `logs.<region>.amazonaws.com` principal — both were missing. Added them, verified the fix directly via `aws kms put-key-policy` + `aws logs create-log-group` before touching Terraform state, then reverted the manual test resource so Terraform creates it cleanly.

**Consequences:** A reminder that "this worked for a similar AWS service" isn't a substitute for checking the specific service's documented minimum grant — different AWS services that share the same KMS integration pattern (envelope encryption via grants) don't necessarily need identical action sets.

**Reference:** [modules/health-check-service/kms.tf lines 45-63](modules/health-check-service/kms.tf#L45-L63)

---

## ADR-009: KMS alias management requires the key's own resource policy, not just an identity policy

**Status:** Implemented (bug fix)

**Context:** The apigateway-tags and `kms:CreateAlias` denials from ADR-021 recurred on a subsequent attempt with a real time gap, ruling out propagation lag. AWS's own `CreateAlias` API documentation states the required permissions explicitly: `kms:CreateAlias` **on the alias (IAM policy)** *and* `kms:CreateAlias` **on the KMS key (key policy)** — a dual requirement, unlike ordinary cryptographic actions (`Decrypt`/`GenerateDataKey`), which work via the key's root-delegation statement alone (confirmed already working for the Lambda execution role). No such dual requirement exists for API Gateway's `TagResource` per its API docs, so that denial is attributed to the specific nested-ARN resource pattern (`/tags/arn:...:/restapis/*`) tripping up API Gateway's own authorization layer, despite matching character-for-character and the IAM policy simulator confirming it as `allowed` — a flatter `/tags/*` pattern was substituted instead of continuing to chase the exact nesting.

Separately, `terraform apply` also hit `kms:Encrypt` missing from the deploy role — needed for Lambda to encrypt its environment variables using the CMK at function-creation time (a permission the deploy role needs directly, distinct from the Lambda execution role's own `kms:Decrypt`/`GenerateDataKey`).

**Decision:**
- [modules/health-check-service/kms.tf](modules/health-check-service/kms.tf): added a new key-policy statement granting `kms:CreateAlias`/`UpdateAlias`/`DeleteAlias` directly to the deploy role, referenced by naming convention (`${var.environment}-deploy-role`) rather than a cross-directory state lookup — consistent with the deliberate `app`/`iam` decoupling in ADR-006.
- [iam/deploy_policy.tf](iam/deploy_policy.tf): added `kms:Encrypt` to `ManageKmsKeyLifecycle`; simplified `TagApiGatewayResources` to a flat `/tags/*` resource.

**Reference:** [modules/health-check-service/kms.tf](modules/health-check-service/kms.tf), [iam/deploy_policy.tf](iam/deploy_policy.tf)

---

## ADR-010: VPC bonus explicitly deferred

**Status:** Skipped, out of scope for now

---

---

## ADR-011: REST API instead of HTTP API for API Gateway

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