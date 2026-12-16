# Deploy scripts — FamilyLedger on AWS

These scripts run the steps of the [Sprint 5 deploy from zero](../sprint-5-fresh-deploy.md) and the [main runbook](../aws-deployment-and-teardown.md). They check each result against the expected values. The runbooks still explain every step: read them first, and use them when a script stops.

Each script exists twice and behaves the same way: [`bash/`](./bash/) for Bash 3.2+ on macOS or Linux, and [`powershell/`](./powershell/) for PowerShell 5.1+ / 7.2+ on Windows, macOS or Linux.

| Script (`bash/…sh` · `powershell/…ps1`) | Runbook part | What it does |
| :--- | :--- | :--- |
| `env` | A.4, Step 7 | Sets the session variables (`REGION`, `ENV`, `ACCOUNT_ID`, folders, stack outputs, cluster id) and the helpers the other scripts use. Source or dot-source it to get the variables in your own shell for the [smoke tests](../smoke-tests.md). |
| `check-tools` | A.1–A.3 | Checks every tool, the Docker engine, the AWS sign-in and the three clones. |
| `gates` | B.1–B.6 | fmt, clippy, tests (with the counts), the five PostgreSQL 16 suites, coverage (≥ 95 % on `debt/repayment/mod.rs` and `fx/mod.rs`), frontend lint/test/build, `sam validate`, the 15 ARM64 binaries. |
| `teardown` | C.1–C.6 | **Deletes the `dev` environment and its data:** services → data → SPA bucket → core → Aurora DSQL cluster → Lambda log groups, then checks nothing is left. Asks you to type the account id (unless `--yes`). |
| `deploy` | D.1–D.10 | cluster → core (two passes for the CloudFront callback) → data → migrations (48) → database grants → services → outputs and `backend/.env.dev` → wiring checks (6 schedules, 5 queue mappings, 14 alarms) → first rate fetch → SPA. Can resume from any step. |
| `deploy-spa` | D.10, runbook §4.1B | Builds the SPA against the deployed stacks, uploads it, invalidates CloudFront. Use it alone for every SPA release. |
| `cognito-client` | [smoke tests "Verify the client"](../smoke-tests.md#verify-the-client-after-the-revert) | `verify` or `repair` the Cognito app client against what `core` deployed; `delete-test-users` removes the smoke-test users. |

## Before you start

- The three repositories are cloned side by side (`backend/`, `frontend-web/`, `documentation/` in one folder), all on the branch you deploy. The scripts find the folders from their own location; set `WORKSPACE` to override.
- The tools of [sprint-5-fresh-deploy.md A.1](../sprint-5-fresh-deploy.md#a1-install-the-tools) are installed. `psql` is optional: without it, the grants step uses Docker (`postgres:16-alpine`).
- You are signed in to AWS (`aws configure` or `aws sso login`) as the deployer identity of [runbook §2.2](../aws-deployment-and-teardown.md#22-deployer-iam-permissions).
- Defaults: `REGION=us-east-1`, `ENV=dev`. To change them, export them (Bash) or set `$env:REGION` / `$env:ENV` (PowerShell) before running a script. `teardown`, `cognito-client repair` and `cognito-client delete-test-users` refuse any `ENV` other than `dev`.
- On Windows, allow local scripts once: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.

## Deploy from zero

Run from the `documentation/` folder. On Bash, run each script as shown (they are executable; `bash deployment/scripts/bash/gates.sh` works too). On PowerShell, prefix each command with `./` from inside `deployment/scripts/powershell`, or give the full path.

| Step | Bash | PowerShell |
| :--- | :--- | :--- |
| 1. Check the workstation | `deployment/scripts/bash/check-tools.sh` | `deployment/scripts/powershell/check-tools.ps1` |
| 2. Gates (30–45 min) | `deployment/scripts/bash/gates.sh` | `deployment/scripts/powershell/gates.ps1` |
| 3. Delete the old environment | `deployment/scripts/bash/teardown.sh` | `deployment/scripts/powershell/teardown.ps1` |
| 4. Deploy (45–60 min) | `deployment/scripts/bash/deploy.sh --skip-spa-checks` | `deployment/scripts/powershell/deploy.ps1 -SkipSpaChecks` |
| 5. Session variables for the smoke tests | `source deployment/scripts/bash/env.sh` | `. deployment/scripts/powershell/env.ps1` |
| 6. Smoke tests | [smoke-tests.md](../smoke-tests.md) §1, §2, §2C, §2D, §2E, then the browser checks of §3 | same |
| 7. Clean up after the smoke tests | `deployment/scripts/bash/cognito-client.sh delete-test-users`, then `… verify` | `deployment/scripts/powershell/cognito-client.ps1 delete-test-users`, then `… verify` |

`sam deploy` shows each change set and asks before applying it. Add `--yes` / `-Yes` to `deploy` to skip the questions once you trust the run.

### Options

| Bash | PowerShell | Effect |
| :--- | :--- | :--- |
| `gates.sh --skip-pg --skip-coverage --skip-frontend --skip-builds` | `gates.ps1 -SkipPg -SkipCoverage -SkipFrontend -SkipBuilds` | skip a part of the gates |
| `teardown.sh --keep-cluster` | `teardown.ps1 -KeepCluster` | keep the Aurora DSQL cluster (drop its tables as in [Sprint 4 checklist §5A](../sprint-4-gate-2-checklist.md#5a-keep-the-cluster-drop-the-tables-default) before deploying again) |
| `teardown.sh --dsql-id <id>` / `deploy.sh --dsql-id <id>` | `-DsqlId <id>` | use this cluster instead of finding it |
| `teardown.sh --yes` | `teardown.ps1 -Yes` | **skip the typed account-id confirmation.** Only for unattended runs where you have already checked the account and the cluster list |
| `deploy.sh --from services` | `deploy.ps1 -From services` | resume at a step (`build cluster core data migrate grants services outputs checks fetch spa`) |
| `deploy.sh --only spa` | `deploy.ps1 -Only spa` | run one step |
| `deploy.sh --callback localhost` | `deploy.ps1 -Callback localhost` | Cognito returns to `http://localhost:4200` instead of CloudFront ([0.4](../sprint-5-fresh-deploy.md#0-decisions-before-you-start)) |
| `deploy.sh --yes` | `deploy.ps1 -Yes` | apply change sets without asking |
| `deploy-spa.sh --skip-checks` | `deploy-spa.ps1 -SkipChecks` | `pnpm build` only, without lint and test |

How the scripts find the Aurora DSQL cluster: `--dsql-id` / `-DsqlId` when given; otherwise the `DsqlClusterIdentifier` parameter of the `data` stack; otherwise the one live cluster tagged `Project=FamilyLedger` and `Environment=<ENV>` (the `deploy` script creates it with those tags). A cluster id left in your shell from an earlier session is ignored, so a torn-down cluster is never reused.

## What the scripts never do

- Write an AWS identifier into a tracked file. The cluster id goes to `sam deploy --parameter-overrides`. The stack outputs go to `backend/.env.<env>`, which is gitignored. `src/environments/environment.deploy.local.ts` (gitignored) is written for the build and removed afterwards, even when the build fails.
- Print or store credentials. The database admin token lives only in the `grants` step's process environment.
- Patch AWS resources by hand. A wiring check that fails is reported, and the fix goes into the templates.
- Delete anything outside this environment's `familyledger-*-$ENV` resources and the Aurora DSQL clusters it uses: the one named by the `data` stack, the ones tagged `Project=FamilyLedger` and `Environment=$ENV`, or the one given with `--dsql-id` / `-DsqlId`. They never delete the `aws-sam-cli-managed-default` stack.

## When a script stops

It prints `FAIL` and the reason, and exits with code 1. Fix the cause, using the troubleshooting table of [sprint-5-fresh-deploy.md](../sprint-5-fresh-deploy.md#if-something-fails), then rerun. For `deploy`, add `--from <step>` / `-From <step>` with the step that failed. Every step can safely run again:
- an unchanged stack is skipped;
- `migrate` finds the migrations already applied;
- `grants` checks the role and the mapping before creating them;
- `fetch` inserts no duplicate rows.

The expected numbers (48 migrations; 772 tests, 91 ignored; 91 PostgreSQL tests; 95 % coverage) are defaults in `env`. When a later commit changes them, set `EXPECTED_MIGRATIONS`, `EXPECTED_TESTS_PASSED`, `EXPECTED_TESTS_IGNORED`, `EXPECTED_PG_PASSED` or `COVERAGE_THRESHOLD` before running. A different test count is only a warning; a different migration count or a lower coverage stops the run.
