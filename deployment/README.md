# Deployment Hub — FamilyLedger on AWS

Start here to deploy, update or tear down HomeHarmony / FamilyLedger (backend **and** frontend) on AWS.

> **Repositories.** The system lives in three separate Git repositories — `backend/`, `frontend-web/` and `documentation/` ([ADR-0004](../decisions/0004-multi-repo-organization.md)). Clone them **side by side**. All links and commands in the runbooks are relative to your clones; no absolute paths or OS-specific locations are required.
>
> | Repo | What it owns for deployment |
> | :--- | :--- |
> | `backend/` | SAM templates & configs (`infrastructure/sam/`), Rust Lambdas, SQL migrations |
> | `frontend-web/` | Angular SPA built and uploaded to S3 + CloudFront |
> | `documentation/` (this one) | The runbooks below and the [deploy scripts](./scripts/README.md) (Bash and PowerShell) |

---

## 1. Which runbook do I need?

| Situation | Go to |
| :--- | :--- |
| **First deployment** of a new environment (`dev` / `staging` / `prod`) | [`aws-deployment-and-teardown.md` §2–§3](./aws-deployment-and-teardown.md) |
| **Routine redeploy** of backend services or the SPA | [`aws-deployment-and-teardown.md` §4.1 / §4.1B](./aws-deployment-and-teardown.md#41-routine-backend-service-deployments-services-stack-only) · scripted: `deploy --only services`, [`deploy-spa`](./scripts/README.md) |
| **New SQL migrations** | [`aws-deployment-and-teardown.md` §4.2](./aws-deployment-and-teardown.md#42-applying-new-schema-migrations) |
| **Upgrade an existing Sprint 2/3 environment to Sprint 4** (one-time schema recreate; adds `debt_planner_service`, `ledger_events` & `debt_events` choreography + DLQs/sweep, `accounts_service`, `ledger_service`, `snapshot_worker`, `44` consolidated migrations, extra DB `GRANT`) | [`aws-deployment-and-teardown.md` §4.4](./aws-deployment-and-teardown.md#44-upgrading-an-existing-sprint-23-environment-to-sprint-4) |
| **Choreography, DLQs & reconciliation sweeps** (`ledger_events` / `debt_events` / `recurring_events` / `planning_events` redrive, stale/failed alarms, failed-ledgerization reset) | [`aws-deployment-and-teardown.md` §4.8](./aws-deployment-and-teardown.md#48-choreography-dlqs--reconciliation-sweep-operations-ledger_events-debt_events-recurring_events--planning_events) |
| **Upgrade a Sprint 4 environment to Sprint 5** (one-time schema recreate, `46` migrations, `INSERT` grant on `exchange_rates`, new `exchange_rate_fetcher`, backend and SPA together) | [`aws-deployment-and-teardown.md` §4.4B](./aws-deployment-and-teardown.md#44b-upgrading-a-sprint-4-environment-to-sprint-5) · step by step: [`sprint-5-gate-2-checklist.md`](./sprint-5-gate-2-checklist.md) |
| **Upgrade a Sprint 5 environment to Sprint 6** (one-time schema recreate, `48` migrations / `30` async indexes, `DELETE` grant on `budget_envelopes`, `recurring_service` + `budget_service` + `planning_service` + `recurring_events` + `planning_events`) | [`aws-deployment-and-teardown.md` §4.4C](./aws-deployment-and-teardown.md#44c-upgrading-a-sprint-5-environment-to-sprint-6) · step by step: [`sprint-6-gate-2-checklist.md`](./sprint-6-gate-2-checklist.md) |
| **Sprint 5/6 release on a new workstation, `dev` rebuilt from zero** (tools, clone, gates, delete every `familyledger-*` resource and the DSQL cluster, deploy again, smoke and browser checks) | [`sprint-5-fresh-deploy.md`](./sprint-5-fresh-deploy.md) · [`sprint-6-gate-2-checklist.md`](./sprint-6-gate-2-checklist.md) · scripted: [`scripts/`](./scripts/README.md) (`check-tools`, `gates`, `teardown`, `deploy`) |
| **Run the steps as scripts** (Bash or PowerShell: check the workstation, gates, teardown, deploy from zero or from any step, SPA release, Cognito client check and repair) | [`scripts/README.md`](./scripts/README.md) |
| **Exchange-rate fetcher** (manual fetch, DLQ, `FailedRateFetches` alarms) | [`aws-deployment-and-teardown.md` §4.9](./aws-deployment-and-teardown.md#49-exchange-rate-fetcher-operations-exchange_rate_fetcher) |
| **Verify a live deployment** (test users, API script, browser checklist) | [`smoke-tests.md`](./smoke-tests.md) |
| **Recreate stacks** but keep the database | [`aws-deployment-and-teardown.md` §4.5](./aws-deployment-and-teardown.md#45-clean-3-stack-recreation-preserving-existing-aurora-dsql-cluster) |
| **Delete everything** (`$0.00` leftovers) | [`aws-deployment-and-teardown.md` §5](./aws-deployment-and-teardown.md#5-complete-teardown-zero-leftover-resources--000-guarantee) · scripted (`dev` only): [`teardown`](./scripts/README.md) |
| Something failed | [`aws-deployment-and-teardown.md` §4.6](./aws-deployment-and-teardown.md#46-observability--common-pitfalls) |

The main runbook, [`aws-deployment-and-teardown.md`](./aws-deployment-and-teardown.md), is the **single source of truth** for deploying and operating the system; [`smoke-tests.md`](./smoke-tests.md) verifies the result. Every command is given for PowerShell and for Bash/Zsh. The [deploy scripts](./scripts/README.md) run the same steps with their expected results checked; when a script and the runbook disagree, the runbook wins and the script is fixed.

---

## 2. What you are deploying (one minute overview)

One Aurora DSQL cluster plus three SAM stacks, deployed in dependency order (`services` depends on `core` and `data`):

| # | Step | Repo | Result |
| :--- | :--- | :--- | :--- |
| 1 | Create the Aurora DSQL cluster (AWS CLI) | — | Database endpoint |
| 2 | Deploy `familyledger-core-{env}` | `backend/` | Cognito, S3 SPA bucket, CloudFront |
| 3 | Deploy `familyledger-data-{env}` | `backend/` | EventBridge bus, IAM roles, `migrate` Lambda |
| 4 | Invoke the `migrate` Lambda | `backend/` | Schema + seed data (`48` migrations / `30` async indexes, `16` system categories, `11` system loan kinds) |
| 5 | Create the least-privilege `familyledger_app` & `familyledger_fx_writer` DB roles | — | Runtime DB access for the service & worker Lambdas (`DELETE` on `budget_envelopes` only) |
| 6 | Deploy `familyledger-services-{env}` | `backend/` | HTTP API Gateway (`61` routes) + `family`, `accounts`, `ledger`, `debt_planner`, `recurring`, `budget`, `planning` Lambdas; `ledger_events`, `debt_events`, `recurring_events`, `planning_events`, `snapshot_worker`, `exchange_rate_fetcher` + SQS/DLQs/schedules/alarms |
| 7 | Copy stack outputs into your local `.env.{env}` and smoke-check the API | `backend/` | API URL, Cognito IDs |
| 8 | Build the SPA and upload it to S3, invalidate CloudFront | `frontend-web/` | Live web app |

Order matters: the frontend (step 8) needs outputs from steps 2 and 6.

---

## 3. Prerequisites

- **AWS**: CLI v2 configured (`aws sts get-caller-identity` works), SAM CLI, and the deployer IAM permissions from [§2.2](./aws-deployment-and-teardown.md#22-deployer-iam-permissions).
- **Backend toolchain**: Rust, `cargo-lambda`, `zig` (ARM64 cross-compile), Docker (integration tests and, optionally, `psql`).
- **Frontend toolchain**: Node.js ≥ 22 and pnpm.
- **Shell**: every command is given in **PowerShell 7+** (`pwsh`, runs on Windows, macOS and Linux) and in **Bash / Zsh**. Bash scripts in the smoke tests also need `curl` and `jq`. Conventions: [§2.1](./aws-deployment-and-teardown.md#21-local-toolchain-backend--frontend).

Never commit real AWS account IDs, Cognito client IDs or API URLs. Keep them in untracked `.env.{env}` files and generated environment files (see the [`backend`](../../backend/README.md) and [`frontend-web`](../../frontend-web/README.md) READMEs).

---

## 4. Before you deploy: verify locally

Run the post-pull checklist ([§3A](./aws-deployment-and-teardown.md#3a-post-pull-verification-checklist-machine-with-docker-aws-sam-cli--cargo-lambda)): Rust lints and tests, Docker integration tests, `sam validate --lint`, ARM64 builds and the SPA build.

---

## 5. Related references

- SAM templates and per-stack notes: [`backend/infrastructure/sam/README.md`](../../backend/infrastructure/sam/README.md)
- Architecture and resource inventory: [`../architecture/system-overview.md`](../architecture/system-overview.md)
- Aurora DSQL constraints: [`../architecture/aurora-dsql.md`](../architecture/aurora-dsql.md)
- Why Kinesis was removed / event publishing: [ADR-0017](../decisions/0017-cdc-and-event-publishing-strategies.md)
