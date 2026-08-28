# Serverless Health Check Service

A `/health` endpoint (API Gateway → Lambda → DynamoDB) deployed to `staging` and `prod` via Terraform, with a GitHub Actions pipeline that plans, security-scans, and applies changes with a manual approval gate before prod.

> This clean implementation follows an earlier draft/test build used to validate the architecture and CI/CD workflows end-to-end against real AWS resources before being rebuilt here as the final, reviewable submission.

Full design rationale, trade-offs, and security decisions are logged in [adr.md](adr.md) — this README covers what you need to run and review the project; ADR entries are linked inline where a decision needs more context than a summary table can give.

---

## 1. What was built

- **API Gateway (REST API)** exposing `GET`/`POST /health`, protected by an API key and a usage-plan quota, with request-body JSON-schema validation so malformed requests never reach Lambda.
- **Lambda function (Python 3.13)** that logs the incoming event to CloudWatch, validates the body contains a `payload` key (400 if missing), writes a record to DynamoDB, and returns `{"status": "healthy", "message": "Request processed and saved."}`.
- **DynamoDB table**, encrypted with a customer-managed KMS key (SSE required by the task; CMK is the bonus).
- **Two isolated environments** (`staging`, `prod`), each with its own KMS key, IAM roles, and Terraform state, deployed from one reusable module.
- **GitHub Actions pipeline**: static checks + security scanning on every PR (no AWS credentials involved), auto-deploy to staging, a reviewable plan for prod, and a manually-approved apply to prod.
- **Three dedicated IAM roles for CI** (not one shared role): a `staging-deploy-role`, a `prod-deploy-role`, and a read-only `prod-plan-role` used only to compute the prod plan — see [§6](#6-security-controls).

## 2. Prerequisites

- Terraform `>= 1.15.0, < 2.0.0`, AWS provider `~> 6.60.0` (pinned in [environments/*/versions.tf](environments/staging/versions.tf)).
- An AWS account with an existing state bucket from [bootstrap/](bootstrap/) (applied once, manually — see [adr.md ADR-003](adr.md#adr-003-bootstrap-self-hosts-its-own-state)).
- The GitHub OIDC provider + deploy roles from [iam/](iam/) applied once, manually, before the pipeline can run (see [adr.md ADR-013/ADR-014](adr.md#adr-014-deploy-role-design)).
- No long-lived AWS keys anywhere — auth is entirely via GitHub OIDC (`aws-actions/configure-aws-credentials`).

**Repository variables** (Settings → Secrets and variables → Actions → Variables), all non-secret role ARNs:

| Variable | Used by | Value source |
|---|---|---|
| `STAGING_DEPLOY_ROLE_ARN` | `deploy-staging` job | `terraform output -raw deploy_role_arns` (`staging` key) in `iam/` |
| `PROD_DEPLOY_ROLE_ARN` | `apply-prod` job | same output, `prod` key |
| `PROD_PLAN_ROLE_ARN` | `plan-prod` job | `terraform output -raw prod_plan_role_arn` in `iam/` |

**GitHub Environments**: a `prod` environment configured with a required reviewer, so `apply-prod` pauses for manual approval. `staging` is also declared as a job environment (for deployment-history visibility in the GitHub UI) but has no protection rules.

## 3. Repository structure

```
bootstrap/                       # State bucket (S3, versioned, SSE, TLS-only). Applied manually, once.
iam/                              # GitHub OIDC provider + CI deploy/plan roles. Applied manually.
modules/health-check-service/     # All application resources: API Gateway, Lambda, DynamoDB, KMS, IAM.
environments/staging/, prod/      # Thin per-environment roots calling the module with their own state/tfvars.
.github/workflows/
  terraform-plan.yml              # PR checks: fmt, validate, Trivy, pip-audit. No AWS credentials.
  terraform-deploy.yml            # Push-to-main pipeline: scan -> deploy staging -> plan prod -> apply prod.
adr.md                            # Architecture Decision Record.
```

## 4. Architecture

```mermaid
flowchart LR
    Client -->|"x-api-key + JSON {payload}"| APIGW["API Gateway REST API\n/health (GET/POST)\nrequest validation + usage plan"]
    APIGW --> Lambda["Lambda (Python 3.13)\nvalidates payload, logs event"]
    Lambda -->|PutItem| DDB[("DynamoDB\nSSE via customer-managed KMS")]
    Lambda -->|logs| CW["CloudWatch Logs\nencrypted via same KMS key"]
```

Each environment (`staging`, `prod`) gets its **own** KMS key, DynamoDB table, Lambda, and API — nothing is shared, so a compromised staging credential or key can't reach prod data. See [adr.md ADR-006/ADR-007](adr.md#adr-007-per-environment-customer-managed-kms-key).

## 5. CI/CD flow

**`terraform-plan.yml`** — runs on every PR touching `environments/**` or `modules/**`. `terraform fmt -check`, `terraform validate` (both environments), a Trivy IaC config scan, and `pip-audit` against the Lambda's dependencies. **No AWS role is ever assumed here** — this is a deliberate choice to eliminate the "pwn request" risk class entirely rather than merely scoping it down ([adr.md ADR-015](adr.md#adr-015-cicd-planapply-split--no-live-aws-credentials-on-pull-requests)).

**`terraform-deploy.yml`** — runs on push to `main` (plus `workflow_dispatch` for manual re-runs):

```mermaid
flowchart LR
    A["security-scan\nTrivy + pip-audit"] --> B["deploy-staging\nplan + apply (auto)"]
    B --> C["plan-prod\nread-only role, posts plan to job summary"]
    C --> D["apply-prod\n(environment: prod - requires approval)"]
```

1. **security-scan** — same Trivy/pip-audit checks as the PR workflow, run again before any apply.
2. **deploy-staging** — assumes `staging-deploy-role`, plans and applies in one job (staging has no approval gate).
3. **plan-prod** — assumes the read-only `prod-plan-role`, posts the full plan to the job summary for review, and uploads the plan **and** the built Lambda zip as an artifact (both are needed by the next job — see [adr.md ADR-017](adr.md#adr-017-cross-job-artifact-passing-for-the-split-planapply-pipeline)).
4. **apply-prod** — gated by the `prod` GitHub Environment's required reviewer; on approval, downloads that exact artifact and applies it — no new plan is computed, so what's approved is exactly what's applied.

## 6. Security controls

| Requirement | Implementation |
|---|---|
| Encryption at rest | DynamoDB SSE via a customer-managed KMS key, one per environment |
| Least privilege / no wildcards | Every IAM statement scoped to a specific resource ARN except the handful AWS makes mandatory (`kms:CreateKey`, list-only actions) — each documented at point of use ([adr.md ADR-012](adr.md#adr-012-documented-mandatory-iam-wildcard-exceptions)) |
| Separate deploy identity | Dedicated `staging-deploy-role` / `prod-deploy-role` per environment via GitHub OIDC — no static AWS keys, ever |
| Read-only prod planning | `plan-prod` uses a separate `prod-plan-role` with no create/update/delete/tag permissions, so a compromised or buggy plan step can't mutate prod ([adr.md ADR-016](adr.md#adr-016-dedicated-read-only-role-for-the-plan-prod-job)) |
| IaC security scanning | Trivy config scan runs before every apply, scoped to what the pipeline actually deploys ([adr.md ADR-019](adr.md#adr-019-security-scan-scope-limited-to-what-the-pipeline-actually-deploys)) |
| Dependency scanning | `pip-audit` against the Lambda's `requirements.txt` |
| Input validation | API Gateway request-validator rejects any body without a `payload` key before Lambda runs; Lambda re-validates the same rule and returns 400 if bypassed |
| API authentication | `x-api-key` required on every request, enforced by a usage plan (also provides quota/throttling) |
| DDoS mitigation | Stage-level throttling plus a per-key usage-plan throttle/quota |
| Manual approval for prod | `apply-prod` gated by a GitHub Environment requiring a reviewer |
| Least-privilege Lambda role | Execution role can only `PutItem` into its own table, write to its own log group, and `Decrypt`/`GenerateDataKey` on its own KMS key |
| State protection | State bucket is versioned, TLS-only, `prevent_destroy`d, with native S3 locking (no shared DynamoDB lock table) |

## 7. Deploying staging

Staging deploys automatically on every push to `main` that touches `environments/**` or `modules/**`. To deploy manually / locally:

```bash
cd environments/staging
terraform init
terraform apply -var-file="staging.tfvars"
```

To trigger it via CI without a code change, run the `Terraform Deploy` workflow manually via `workflow_dispatch` (Actions tab → Terraform Deploy → Run workflow).

## 8. Testing the `/health` endpoint

```bash
API_URL=$(terraform -chdir=environments/staging output -raw api_invoke_url)
API_KEY=$(terraform -chdir=environments/staging output -raw api_key_value)

curl -X POST "${API_URL}/health" \
  -H "x-api-key: ${API_KEY}" \
  -H "Content-Type: application/json" \
  -d '{"payload": "hello"}'
```

Expected response: `{"status": "healthy", "message": "Request processed and saved."}`. Omitting `payload` returns a `400`.

## 9. Assumptions and scope

- `staging` and `prod` share one AWS account (single-account, environment-scoped IAM isolation) rather than separate accounts — a reasonable trade-off for this project's scope; a production system with stricter blast-radius requirements would likely use separate accounts per environment.
- `bootstrap/` and `iam/` are intentionally applied manually and are out of scope for the CI/CD pipeline itself (they provision the pipeline's own prerequisites — a bootstrap problem that can't be resolved by the pipeline they create).

## 10. Bonus items implemented

- [x] Reusable Terraform module (`modules/health-check-service`) called by both environments.
- [x] Lambda packaging automated in the pipeline (`archive_file` + CI-built zip shipped as an artifact between jobs).
- [x] Manual approval gate before prod (`environment: prod`).
- [x] Customer-managed KMS key for encryption (DynamoDB, CloudWatch Logs, Lambda environment variables).
- [x] API Gateway request validation — invalid requests rejected before reaching Lambda.
- [x] API key authentication (`x-api-key` + usage plan).
- [ ] Lambda in its own VPC — not implemented (see [§9](#9-assumptions-and-scope)).

## 11. Proof of a working deployment

> Screenshots below should have account IDs, role ARNs, API keys/tokens, and IP addresses redacted or cropped out. Resource *names* (following the `env-resourcename` convention) are fine to show — they're not sensitive.

**GitHub Actions — full pipeline run**
_Shows: `terraform-deploy.yml` run with `security-scan`, `deploy-staging`, `plan-prod`, and `apply-prod` all green. Redact: none needed beyond the default GitHub UI._
    
![Terraform Deploy pipeline run, all jobs green](docs/screenshots/pipeline-run.png)

**GitHub Actions — security scanning step**
_Shows: Trivy and/or pip-audit step output with a clean/passing scan. Redact: nothing sensitive expected._

![Trivy and pip-audit scan output](docs/screenshots/security-scan.png)

**GitHub — production approval gate**
_Shows: the `apply-prod` job paused on "Waiting for review" with the `prod` environment's required reviewer, plus the approval action. Redact: reviewer's GitHub handle if desired._

![apply-prod job waiting for manual approval](docs/screenshots/prod-approval-gate.png)

**AWS Console — Lambda**
_Shows: the `prod-health-check-function` overview with runtime, the attached execution role name, and environment variables (table name only — no secrets are stored there). Redact: account ID in the ARN._

![Lambda function overview](docs/screenshots/lambda-function.png)

**AWS Console — DynamoDB (persistence + encryption)**
_Shows: two shots — (1) the `prod-requests-db` table's items tab with at least one saved health-check record, and (2) the table's "Encryption" tab showing SSE enabled with the customer-managed KMS key. Redact: account ID in the KMS key ARN._

![DynamoDB table items](docs/screenshots/dynamodb-items.png)

![DynamoDB encryption settings](docs/screenshots/dynamodb-encryption.png)

**AWS Console — CloudWatch Logs**
_Shows: the Lambda's log group with at least one invocation's log entries (the logged request event). Redact: account ID in the log group ARN; any values inside logged payloads if they contain test data you don't want public._

![CloudWatch log entries for a Lambda invocation](docs/screenshots/cloudwatch-logs.png)

**AWS Console / CLI — Terraform state & backend protections**
_Shows: the S3 state bucket with versioning enabled and default encryption, ideally alongside the bucket policy denying non-TLS requests. Redact: account ID in the bucket name/ARN (the bucket is named `tfstate-<account-id>`)._

![State bucket versioning, encryption, and TLS-only policy](docs/screenshots/state-bucket-protections.png)
