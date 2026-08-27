# Architecture Decision Record

Log of the decisions made while building the Terraform + CI/CD solution.

---

## ADR-001: `.gitignore` excludes Terraform artifacts, but keeps the lock file

**Status:** Implemented

**Decision:** Ignore `.terraform/`, `*.tfstate*`, `*.tfvars` (secrets risk), crash logs, and override files. Deliberately do **not** ignore `.terraform.lock.hcl` — it's committed so everyone (CI included) resolves the same provider version/checksums.

**Reference:** [.gitignore](.gitignore)

---