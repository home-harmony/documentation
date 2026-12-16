# Sprint 5 Release — New Workstation and AWS Deploy From Zero (dev)

Written 2026-12-11, when Sprint 5 was code-complete (backend B0–B5, frontend U0–U4b). This guide takes you from an empty computer to a working Sprint 5 `dev` environment built from nothing: it **deletes** whatever `familyledger-*` resources exist in the account and region, then deploys everything again.

It does not repeat the long command listings. It puts the existing runbooks in order and gives the Sprint 5 values to expect at each step:

- [`aws-deployment-and-teardown.md`](./aws-deployment-and-teardown.md) ("runbook"): toolchain, teardown (§5), bootstrap from zero (§3);
- [`sprint-5-gate-2-checklist.md`](./sprint-5-gate-2-checklist.md) ("checklist"): offline gates, coverage, builds, wiring checks, smoke tests;
- [`smoke-tests.md`](./smoke-tests.md): API and browser checks.

Commands are Bash / Zsh; the runbook has PowerShell for every step. **Stop at the first step that does not give the expected result**, note the step, command and exact output, and do not continue to the next part.

> [!TIP]
> **Scripted path.** Parts A–D are also scripts, in Bash and PowerShell, in [`scripts/`](./scripts/README.md). They check the expected values of each step and stop at the first difference. Make the Part 0 decisions first, then run from `documentation/`:
>
> | Part | Bash | PowerShell |
> | :--- | :--- | :--- |
> | A | `deployment/scripts/bash/check-tools.sh` | `deployment/scripts/powershell/check-tools.ps1` |
> | B | `deployment/scripts/bash/gates.sh` | `deployment/scripts/powershell/gates.ps1` |
> | C | `deployment/scripts/bash/teardown.sh` | `deployment/scripts/powershell/teardown.ps1` |
> | D | `deployment/scripts/bash/deploy.sh --skip-spa-checks` (add `--callback localhost` if you chose localhost in 0.4) | `deployment/scripts/powershell/deploy.ps1 -SkipSpaChecks` (`-Callback localhost`) |
> | E | `source deployment/scripts/bash/env.sh`, then [`smoke-tests.md`](./smoke-tests.md); afterwards `deployment/scripts/bash/cognito-client.sh delete-test-users` and `… verify` | `. deployment/scripts/powershell/env.ps1`, then the smoke tests; afterwards `deployment/scripts/powershell/cognito-client.ps1 delete-test-users` and `… verify` |
>
> The sections below stay the reference for what each step does and what to do when it fails.

| Part | What | Time |
| :--- | :--- | :--- |
| 0 | Decisions before you start | 5 min |
| A | Prepare the new computer | 1–2 h (installs) |
| B | Offline gates and builds | 30–45 min |
| C | Tear down the existing environment | 20–30 min |
| D | Deploy from zero | 45–60 min |
| E | Smoke tests | 30–45 min |
| F | Record results and close the sprint | 15 min |

---

## 0. Decisions before you start

1. **Branch.** Deploy from `feature/sprint-5` in all three repositories. Merging to `main` happens after this guide passes (Part F), so a broken deploy never lands on `main`.
2. **Sprint 4 close-out (W0).** Skip it. A deploy from zero ships the Sprint 4 CSP fix and the current SPA anyway; record W0 as "confirmed through the Sprint 5 deploy from zero" in Part F.
3. **Aurora DSQL cluster.** This guide **deletes the cluster** and creates a new one (a real "from zero"; all `dev` data is lost, and it cannot be undone). To keep the cluster and only drop its tables, follow [runbook §4.5](./aws-deployment-and-teardown.md#45-clean-3-stack-recreation-preserving-existing-aurora-dsql-cluster) and [Sprint 4 checklist §5A](./sprint-4-gate-2-checklist.md#5a-keep-the-cluster-drop-the-tables-default) instead of C.4 and D.1.
4. **Where users sign in.** Cognito accepts **one** callback URL per environment (`template.yaml`). Choose:
   - **CloudFront (recommended for this release):** the deployed site works; running the SPA on `localhost:4200` cannot sign in. Part D deploys `core` twice for this (D.2 and D.9).
   - **localhost:** skip D.9; test the browser checks with `pnpm start` ([`smoke-tests.md` §3](./smoke-tests.md#run-the-spa-locally-against-a-live-dev-backend-optional)).
5. **`fx/mod.rs` coverage threshold.** The plan proposes ≥ 95 % (checklist §3). Decide whether to confirm it; Part B.3 measures it.

**Only for `dev`.** Never run Part C against `staging` or `prod`.

---

## A. Prepare the new computer

### A.1 Install the tools

| Tool | Version | Used for |
| :--- | :--- | :--- |
| `git` | any recent | clone |
| Rust (`rustup`, `cargo`) | current stable (the workspace uses edition 2024, so ≥ 1.85) | backend |
| `cargo-lambda` | ≥ 1.9.2 | ARM64 Lambda builds |
| `zig` | ≥ 0.17.1 | cross-compiler for `cargo-lambda` |
| `cargo-llvm-cov` | latest | coverage report |
| `cargo-audit` | latest (optional) | dependency audit |
| Docker (Docker Desktop or Rancher Desktop) | running | PostgreSQL 16 test suites, optional `psql` |
| AWS CLI | v2 | everything in AWS |
| AWS SAM CLI | latest | deploy |
| `psql` | 16 (or use the Docker image `postgres:16-alpine`) | database role bootstrap |
| Node.js | ≥ 22 | SPA |
| `pnpm` | ≥ 12 | SPA |
| `jq`, `curl`, `uuidgen` | any | smoke tests, S3 cleanup |

macOS example (Homebrew):

```bash
brew install git awscli aws-sam-cli jq zig node pnpm libpq
brew install cargo-lambda/tap/cargo-lambda
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh      # Rust
cargo install cargo-llvm-cov cargo-audit
# Docker Desktop or Rancher Desktop: install from the vendor and start it
```

Windows and Linux: [runbook §2.1](./aws-deployment-and-teardown.md#21-local-toolchain-backend--frontend) lists the package managers. Then check every tool answers (or run [`check-tools`](./scripts/README.md) after A.3):

```bash
git --version; cargo --version; cargo lambda --version; zig version; cargo llvm-cov --version
docker info --format '{{.ServerVersion}}'; aws --version; sam --version
node --version; pnpm --version; jq --version; psql --version || echo "psql missing: use Docker"
```

### A.2 AWS access

Configure credentials for the deployer identity (profile, SSO or access key; never paste them into a file in a repository):

```bash
aws configure            # or: aws configure sso
aws sts get-caller-identity
```

The identity needs the permissions in [runbook §2.2](./aws-deployment-and-teardown.md#22-deployer-iam-permissions): stack and IAM role management for `familyledger-*`, `iam:PassRole` to Lambda and Scheduler, SQS, Scheduler, EventBridge, CloudWatch alarms, S3, CloudFront, Cognito, and `dsql:*Cluster` + `dsql:DbConnectAdmin`.

### A.3 Clone the repositories side by side

```bash
mkdir -p ~/RustProjects/home-harmony && cd ~/RustProjects/home-harmony
for r in backend documentation frontend-web; do
  git clone <your-remote>/$r.git "$r"        # the same remote you push to
  git -C "$r" checkout feature/sprint-5
  git -C "$r" log --oneline -1
done
```

Expected (or later commits on `feature/sprint-5`):

| Repository | Commit |
| :--- | :--- |
| `backend` | `bbc8043` feat(debt): Sprint 5 B4 |
| `frontend-web` | `3405c57` feat(accounts-lookup) (U4b) |
| `documentation` | the commit that contains this file |

### A.4 Session variables

Open one shell for all of Parts B–E and keep it open (later steps reuse variables). `source deployment/scripts/bash/env.sh` (PowerShell: `. deployment/scripts/powershell/env.ps1`) sets the same variables and loads the stack outputs that exist:

```bash
export WORKSPACE="$HOME/RustProjects/home-harmony"
export BACKEND_DIR="$WORKSPACE/backend"
export SAM_DIR="$BACKEND_DIR/infrastructure/sam"
export FRONTEND_DIR="$WORKSPACE/frontend-web"
export REGION="us-east-1"
export ENV="dev"
export ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
cfn_output() { aws cloudformation describe-stacks --stack-name "$1" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text; }
```

---

## B. Offline gates and builds

Nothing here touches AWS except `sam validate`. Scripted: [`gates`](./scripts/README.md) runs B.1–B.6 and saves the coverage report.

| Step | Do | Expected |
| :--- | :--- | :--- |
| B.1 | Checklist [§2](./sprint-5-gate-2-checklist.md#2-offline-gates): `cargo fmt --check`, `clippy`, `cargo test --workspace` | no diff; 0 warnings; **582 passed, 0 failed, 68 ignored** (580 before the `fx/mod.rs` coverage tests of 2026-12-12) |
| B.2 | Checklist §2: the three PostgreSQL 16 suites (Docker running) | **68 passed** (`migrations_pg`: 46 migrations, 28 async indexes, 16 categories, 11 loan kinds) |
| B.3 | Checklist [§3](./sprint-5-gate-2-checklist.md#3-coverage-report): `cargo llvm-cov -p domain --summary-only` | `debt/repayment/mod.rs` ≥ 95 %; `fx/mod.rs` ≥ 95 % (threshold confirmed 2026-12-12; measured 99.25 %) |
| B.4 | Frontend: `cd "$FRONTEND_DIR" && pnpm install --frozen-lockfile && pnpm lint && pnpm test && pnpm build` | lint clean; **285 passed (57 files)** (282 / 56 before the 2026-12-14 invite dialog fix); build without budget warnings, initial ≈ 493.5 kB |
| B.5 | Checklist [§4](./sprint-5-gate-2-checklist.md#4-sam-validate---lint-3-templates): `sam validate --lint` on the 3 templates | each `is a valid SAM Template`, no `E…` |
| B.6 | Checklist [§5.1](./sprint-5-gate-2-checklist.md#51-arm64-lambdas-8-packages--10-binaries): 8 `cargo lambda build` packages | **10** folders in `target/lambda/`, each `bootstrap` is `ARM aarch64` |

Save the coverage report for the PR: `SQLX_OFFLINE=true cargo llvm-cov -p domain --summary-only > target/llvm-cov-domain-summary.txt`.

---

## C. Tear down the existing environment

Scripted: [`teardown`](./scripts/README.md) runs C.1–C.6 after you type the account id (`--keep-cluster` / `-KeepCluster` for the choice in 0.3).

### C.1 See what exists

```bash
aws cloudformation list-stacks --region "$REGION" \
  --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE UPDATE_ROLLBACK_COMPLETE ROLLBACK_COMPLETE DELETE_FAILED \
  --query "StackSummaries[?starts_with(StackName, 'familyledger')].[StackName,StackStatus]" --output table
aws dsql list-clusters --region "$REGION"
```

If nothing is listed, go to Part D. Otherwise note the cluster identifier, then double-check the account (`echo "$ACCOUNT_ID"`) and region: the next steps delete all data in them.

### C.2 Delete `services`, then `data`

[Runbook §5.1](./aws-deployment-and-teardown.md#51-delete-services--data-stacks-services--data). No queue draining is needed: the queues are deleted with the stack.

### C.3 Empty the SPA bucket, delete `core`

[Runbook §5.2](./aws-deployment-and-teardown.md#52-empty-versioned-s3-spa-bucket--delete-core-stack-core). This also deletes the Cognito user pool and every user in it. CloudFront takes 3–8 minutes.

### C.4 Delete the Aurora DSQL cluster

[Runbook §5.3](./aws-deployment-and-teardown.md#53-disable-deletion-protection--delete-aurora-dsql-cluster) (turn off deletion protection, then delete). Skip if you chose to keep the cluster in 0.3.

### C.5 Leftovers the stacks do not own

The templates do not declare log groups, so Lambda log groups outlive the stacks. Delete them so the new deploy's logs are not mixed with old ones:

```bash
aws logs describe-log-groups --log-group-name-prefix "/aws/lambda/familyledger-" --region "$REGION" \
  --query "logGroups[].logGroupName" --output text | tr '\t' '\n' | while read -r g; do
    [ -n "$g" ] && aws logs delete-log-group --log-group-name "$g" --region "$REGION" && echo "deleted $g"
  done
```

### C.6 Verify nothing is left

[Runbook §5.5](./aws-deployment-and-teardown.md#55-verify-zero-remaining-resources). Expected: no `familyledger*` stacks (a stack in `DELETE_FAILED` must be fixed first), no cluster (or only the one you kept), no `familyledger` event bus or user pool.

Leave the `aws-sam-cli-managed-default` stack ([runbook §5.4](./aws-deployment-and-teardown.md#54-optional-remove-sam-cli-staging-stack)); `sam deploy` reuses it.

---

## D. Deploy from zero

Scripted: [`deploy`](./scripts/README.md) runs D.1–D.10 as the steps `build cluster core data migrate grants services outputs checks fetch spa`. D.9's second `core` pass (callback on CloudFront) runs inside the `core` step, right after the first pass and resumes with `--from <step>` / `-From <step>`.

[Runbook §3](./aws-deployment-and-teardown.md#3-clean-end-to-end-bootstrap-from-zero-to-working-system), Steps 1–8, with these Sprint 5 values. The runbook passes the cluster identifier with `--parameter-overrides`; keep it that way and do **not** write the new identifier into `samconfig-*.toml` (no AWS identifiers in Git).

| Step | Runbook | Sprint 5 notes and expected result |
| :--- | :--- | :--- |
| D.1 | Step 1: create the cluster | wait for `"status": "ACTIVE"`; `export DSQL_ID=…` and `export DSQL_ENDPOINT="$DSQL_ID.dsql.$REGION.on.aws"` |
| D.2 | Step 2: deploy `core` | first pass with the `localhost` callback URLs as written there. Then `export CLOUDFRONT_URL="$(cfn_output "familyledger-core-$ENV" CloudFrontUrl)"` |
| D.3 | Step 3: deploy `data` | creates `familyledger-migrate-dev`, EventBridge bus and roles |
| D.4 | Step 4: run `migrate_runner` | exactly `{"message":"Schema migrations completed successfully","total_migrations":46,"applied_now":46,"already_applied":0,"active_async_jobs":0}`; if it times out while async indexes build, invoke again and expect `applied_now: 0, already_applied: 46` |
| D.5 | Step 5: create `familyledger_app` and grants | the runbook already grants `SELECT, INSERT` on `exchange_rates` (the fetcher writes it) |
| D.6 | Step 6: deploy `services` | uses the 10 binaries from B.6; creates the HTTP API with `GET /exchange-rates`, `POST /loans/{id}/link`, `/unlink`, `GET /loans/repayment-plan`, the `exchange_rate_fetcher` function, its schedule, DLQ and 3 alarms |
| D.7 | Step 7: load outputs | `API_URL`, `CLIENT_ID`, `CLOUDFRONT_URL`, user pool id; `curl -s -o /dev/null -w '%{http_code}' "$API_URL/profile/families"` → `401` |
| D.8 | Checklist [§8.4](./sprint-5-gate-2-checklist.md#84-wiring-checks) wiring checks, then [§9](./sprint-5-gate-2-checklist.md#9-first-exchange-rate-fetch) first rate fetch | 4 schedules `ENABLED`; fetcher retries 2 with the DLQ as on-failure destination; 3 alarms; 3 event source mappings `Enabled`. Fetch: `{"bnm_inserted":N,"ecb_inserted":M}` with N, M > 0; a second invoke gives `0`, `0` |
| D.9 | Step 8 note "CloudFront / Custom Domain Cognito Alignment": deploy `core` again with `CognitoCallbackUrl=$CLOUDFRONT_URL/auth/callback CognitoLogoutUrl=$CLOUDFRONT_URL/auth/logout` | change set: the user pool client only. Skip if you chose localhost in 0.4 |
| D.10 | Step 8: build and upload the SPA, invalidate CloudFront | from `frontend-web` `feature/sprint-5`; the step writes `environment.prod.ts` temporarily and restores it with `git checkout`, so `git status` is clean afterwards |

**Scheduler DLQ permission (open item).** In D.8, if the role of `familyledger-exchange-rate-fetch-dev` has no `sqs:SendMessage` on `familyledger-exchange-rate-fetch-dlq-dev`, write it down and continue: failed fetches still reach the DLQ through the Lambda's on-failure destination; only schedules that cannot be delivered at all would be lost. The fix is an explicit scheduler role in `services-template.yaml`, not a manual change to the role.

---

## E. Smoke tests

Checklist [§10](./sprint-5-gate-2-checklist.md#10-smoke-tests), in one shell, in order (the database is empty):

1. `smoke-tests.md` §1: two test users and their `IdToken`s; **run the "revert" command at the end of §1** even if something failed.
2. §2 API, §2C Debt Planner, §2D Sprint 5: expected lines are in the checklist §10 table.
3. Logs, DLQs and the reconciliation sweep (checklist §10 step 5): no `ERROR` lines, every DLQ `0`, sweep `"pending_count":0,"stale_count":0,"failed_payment_ids":[]`.
4. Browser: [`smoke-tests.md` §3](./smoke-tests.md#checklist) checks **1–9** at `$CLOUDFRONT_URL` (check 9 is the Sprint 5 UI).
5. Clean up the test users and confirm the app client is back to its template settings with [`smoke-tests.md` "Verify the client after the revert"](./smoke-tests.md#verify-the-client-after-the-revert) (checklist §10 step 7): auth flows `ALLOW_USER_SRP_AUTH ALLOW_REFRESH_TOKEN_AUTH`, `COGNITO` provider, `PreventUserExistenceErrors` `ENABLED`.

---

## F. Record the results and close the sprint

Give the results to the agent, or edit the files yourself:

1. [`sprint_5_plan.md`](../roadmap/sprint-5/sprint_5_plan.md) §10:
   - B0–B5 → ✅ "deployed from zero to `dev` (date), smoke tests §2/§2C/§2D and browser 1–9 passed";
   - W0 → "skipped: confirmed through the Sprint 5 deploy from zero";
   - the B.1–B.4 numbers, the coverage of `debt/repayment/mod.rs` and `fx/mod.rs`, and your decision on the `fx/mod.rs` threshold;
   - the D.8 scheduler-role result.
2. Attach `target/llvm-cov-domain-summary.txt` to the backend PR.
3. Open one PR per repository from `feature/sprint-5` to `main`, merge after review, and tag if you tag releases.
4. Items that stay open after the deploy are listed in the plan's "Sprint 5 close-out" section (human decisions and Sprint 6 hand-offs).

### If something fails

| Symptom | Where to look |
| :--- | :--- |
| A stack ends in `ROLLBACK_COMPLETE` or `DELETE_FAILED` | `aws cloudformation describe-stack-events --stack-name <stack> --region "$REGION" --max-items 20`; delete the stack and redeploy that step |
| `migrate_runner` error | runbook [§4.6](./aws-deployment-and-teardown.md#46-observability--common-pitfalls) |
| `42501 permission denied` in a service log | D.5 grants were not applied, or applied before D.4 |
| Rate fetch error | runbook [§4.9](./aws-deployment-and-teardown.md#49-exchange-rate-fetcher-operations-exchange_rate_fetcher); the function needs outbound HTTPS to `www.bnm.md` and `api.frankfurter.app` |
| Sign-in redirect error `redirect_mismatch` | the `core` callback URL does not match the site you opened (0.4, D.9) |
| Browser calls fail with a CORS error; `OPTIONS` preflight returns `404`; `aws apigatewayv2 get-api` shows `CorsConfiguration: null` | `services-template.yaml` must list `AllowOrigins` items one by one (CloudFront URL, then `Fn::If [IsDev, "http://localhost:4200", !Ref AWS::NoValue]`); a top-level `Fn::If` around the whole list makes SAM drop CORS. Fixed in backend `51cd014`; redeploy `services` |
| SPA loads unstyled; console shows a CSP violation for an inline script or event handler | the production build must keep `optimization.styles.inlineCritical: false` in `angular.json` (critical-CSS inlining adds an inline `onload` handler that `script-src 'self'` blocks). Fixed in frontend-web `737db2d`; rebuild and upload the SPA |
| Hosted UI shows `/error`, or sign-in tells which emails have an account | the app client lost settings after an `update-user-pool-client` call; check and repair it with [`smoke-tests.md` "Verify the client after the revert"](./smoke-tests.md#verify-the-client-after-the-revert) (a `core` redeploy without template changes does not repair it) |
| Ledger status stays `pending` | runbook [§4.8](./aws-deployment-and-teardown.md#48-choreography-dlqs--reconciliation-sweep-operations-ledger_events-debt_events-recurring_events--planning_events) |
