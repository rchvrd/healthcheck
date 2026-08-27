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