# Security Audit & Remediation Plan — HomeHarmony (`FamilyLedger`)

> **Date**: 2026-12-15  
> **Scope**: `backend/`, `documentation/`, `frontend-web/` (plus sibling `frontend-web-svelte/` and umbrella workspace ignore rules) — SAM templates, deployment scripts (Bash & PowerShell), runbooks, `.gitignore` / `.antigravityignore`, full Git commit history, and auth/HTTP application boundaries.  
> **Redaction Policy**: All historical AWS identifiers discovered in Git history are masked below; no live secrets or credentials are included in this document.

---

## 1. Executive Summary

- **HEAD Working Tree (Tracked Files)**: **Clean of live secrets, tokens, keys, and AWS IDs.** All tracked `samconfig*.toml`, `.env.example`, `environment*.ts`, deployment scripts, and current runbooks use placeholders (`<YOUR_DSQL_CLUSTER_ID>`, `YOUR_ACCOUNT_ID`, `us-east-1_XXXXXXXXX`). No AWS access keys (`AKIA`/`ASIA`), private keys, Google OAuth secrets (`GOCSPX-`), or live JWTs were found in `HEAD` or Git history across any repository.
- **Git Commit History (`backend` & `documentation`)**: **Contains real private AWS service identifiers** from Sprints 1–2 (12-digit AWS Account ID, Aurora DSQL cluster ID/endpoint, two Cognito User Pool IDs + App Client IDs, two API Gateway URLs, two CloudFront domains, and the S3 SPA bucket name). `frontend-web` and `frontend-web-svelte` histories are clean.
- **Findings Summary**: **3 High**, **7 Medium**, and **5 Low / Hardening** findings across IAM/DSQL blast radius, `PreSignUp` account status handling, Google OAuth secret transit, CSP wildcards, ignore-file gaps, and deployment script hardening.

| Severity | ID | Area | Summary |
| :--- | :--- | :--- | :--- |
| **High** | `HIGH-1` | Git History | Private AWS Account ID, DSQL cluster ID, Cognito Pool/Client IDs, API Gateway & CloudFront URLs persist in `backend` and `documentation` commit history |
| **High** | `HIGH-2` | SAM / IAM / DSQL | Single shared `FamilyLedgerServiceRole` and `familyledger_app` DB role across all 12 runtime Lambdas, including internet-facing `exchange_rate_fetcher` |
| **High** | `HIGH-3` | Auth (`PreSignUp`) | `cognito_pre_signup` deletes any non-`Confirmed` native user (including `ResetRequired`, `Compromised`, `ForceChangePassword`) on Google sign-in |
| **Medium** | `MED-1` | Ignore Rules | `documentation/.gitignore`, `frontend-web/.gitignore`, and `.antigravityignore` omit `.aws-resources.md` and/or `.env*` |
| **Medium** | `MED-2` | SAM / Secrets | `GoogleClientSecret` passed via CLI `--parameter-overrides` (`CORE_EXTRA_PARAMS`) and stored plaintext in Cognito IdP |
| **Medium** | `MED-3` | SAM / Cognito | `CognitoCallbackUrl` / `CognitoLogoutUrl` allow `http://localhost:4200/*` even in `staging` and `prod` |
| **Medium** | `MED-4` | CloudFront CSP | Broad wildcards in `connect-src` (`*.execute-api`, `*.auth.*.amazoncognito.com`) and `img-src` (`https:`) |
| **Medium** | `MED-5` | SPA Deploy Scripts | `deploy-spa.{sh,ps1}` transiently overwrites git-tracked `environment.prod.ts` with live AWS IDs and unescaped interpolation |
| **Medium** | `MED-6` | Scripts / Runbooks | Sprint 6 drift: `recurring_events` missing from `HH_LAMBDA_BINARIES` / `step_checks`; runbook Step 5 SQL grants omit `UPDATE` on `recurring_payment_records` / `goal_contributions` |
| **Medium** | `MED-7` | HTTP Client (`FX`) | `exchange_rate_fetcher` reads unbounded HTTP response bodies and allows HTTPS $\rightarrow$ HTTP downgrade redirects / non-HTTPS env overrides |
| **Low** | `LOW-1` | SAM Hardening | Missing `aws:SourceArn` on `ExchangeRateFetchDlqPolicy`, missing S3 `aws:SecureTransport` deny, `CognitoAdvancedSecurityMode` defaults to `AUDIT` in `prod`, no explicit `LogGroup` retention |
| **Low** | `LOW-2` | Scripts | Unnecessary `eval` in `env.sh`; predictable `/tmp` filename in `cognito-client.ps1`; 1-hour DSQL admin token TTL (`3600s`) |
| **Low** | `LOW-3` | Smoke-Test Docs | Static documented password (`HomeHarmony#Dev2026`) and non-trapped `ALLOW_ADMIN_USER_PASSWORD_AUTH` toggle in `smoke-tests.md` |
| **Low** | `LOW-4` | Local `.env` | Generated `backend/.env.{env}` defaults `DATABASE_URL` to `admin` instead of `familyledger_app` |
| **Low** | `LOW-5` | SPA Auth | `sanitizeReturnUrl` should also block `/\evil.com`; `AuthService` can add OIDC `nonce` + `iss` validation and Cognito `RefreshTokenRotation` |

---

## 2. Detailed Findings

### 2.1 Secrets, Private Tokens & Service IDs

#### `[HIGH-1]` Private AWS Account & Service IDs Persist in `backend` and `documentation` Git History
Although scrubbed from `HEAD` (noted in `backend/infrastructure/sam/README.md` L100), `backend/.env.dev` and real cluster/account identifiers were previously committed and remain reachable via `git log`:

- **`backend` repository history**:
  - `.env.dev` was committed in `5941cfe` (2026-08-31) and updated in `dca3847` (2026-11-23), then untracked in `295f245` (2026-11-24). Those commits expose real Cognito User Pool IDs (`us-e****Ul2F`, `us-e****NamX`), Cognito Web Client IDs, API Gateway URLs (`lqnz****.com`, `49yj****.com`), CloudFront domains (`d3w0****.net`, `d385****.net`), and DSQL endpoint (`4bub****.aws`).
  - `backend/infrastructure/sam/samconfig-data.toml` and `samconfig-services.toml` contained the real 26-char DSQL Cluster ID (`4bub****v7m`) prior to replacement with `<YOUR_DSQL_CLUSTER_ID>`, as did commits `c9e8f00` and `226fb88`.
- **`documentation` repository history**:
  - Commits `6bd41a1`, `bd4e9af`, `6b9be44`, `7632934`, `9fec9b8`, `9879c15`, and `290163f` contain the real **12-digit AWS Account ID** (`****8071`), S3 SPA bucket (`fami****8071`), Cognito User Pool ID (`us-e****Ul2F`), and DSQL endpoint (`4bub****.aws`).

#### `[MED-1]` `.gitignore` and `.antigravityignore` Gaps Across Multi-Repo Workspace
- Local untracked files `backend/.env.dev` and `backend/.aws-resources.md` exist on disk and are ignored by `backend/.gitignore` (L12–L16).
- `documentation/.gitignore` (L1–L5) does **not** ignore `.env`, `.env.*`, or `.aws-resources.md`, and `frontend-web/.gitignore` (L47–L51) does not ignore `.aws-resources.md`.
- Umbrella `.antigravityignore` (L72–L91) excludes `.env*` from AI context indexing, but omits `.aws-resources.md` / `**/.aws-resources.md` (which `deployment/aws-deployment-and-teardown.md` L353 instructs operators to populate with raw `aws dsql` cluster JSON).

---

### 2.2 AWS SAM Templates & IAM / DSQL Architecture

#### `[HIGH-2]` Single Shared IAM Role (`FamilyLedgerServiceRole`) & DB Role (`familyledger_app`) Across All 12 Runtime/Worker Lambdas
- In `backend/infrastructure/sam/data-stream-template.yaml` (L25–L59) and `services-template.yaml` (L89–L90), all 7 HTTP microservices, all 4 SQS event workers, and `exchange_rate_fetcher` share one IAM role (`familyledger-service-role-${Environment}`) and one Aurora DSQL login role (`familyledger_app`).
- `services-template.yaml` attaches all SQS consumer inline policies (`SnapshotWorkerQueueConsumePolicy`, `LedgerEventsQueueConsumePolicy`, `DebtEventsQueueConsumePolicy`, `RecurringEventsQueueConsumePolicy`, `ExchangeRateFetcherDlqSendPolicy`) directly onto that single shared role.
- `deployment/scripts/bash/deploy.sh` (L210–L213) and `deploy.ps1` (L225–L230) grant `familyledger_app` `SELECT, INSERT, UPDATE` across all 16 mutable tables (including `family_members`, `family_invite_tokens`, and `ledger_transactions`).
- **Impact**: `exchange_rate_fetcher` parses untrusted external HTTP responses from `www.bnm.md` and `api.frankfurter.app`, yet runs with `UPDATE` privileges on RBAC/ledger tables and SQS/EventBridge access across the platform.

#### `[MED-2]` `GoogleClientSecret` Passed via CLI Parameter Override & Stored Plaintext in Cognito
- `backend/infrastructure/sam/template.yaml` (L30–L35, L137–L152) passes `GoogleClientSecret` as a CloudFormation parameter (`NoEcho: true`).
- `deployment/scripts/bash/deploy.sh` (L28–L29) and `deploy.ps1` (L21–L23) pass `CORE_EXTRA_PARAMS="GoogleClientId=... GoogleClientSecret=..."` into `sam deploy --parameter-overrides`, exposing the secret in OS process arguments (`ps`), shell history, and CI logs. `cognito-idp:DescribeIdentityProvider` also returns `ProviderDetails.client_secret` in plaintext to Cognito read principals.

#### `[MED-3]` `CognitoCallbackUrl` / `CognitoLogoutUrl` Allow `http://localhost:4200/*` in `staging` and `prod`
- `backend/infrastructure/sam/template.yaml` (L13–L24) defaults both URLs to `http://localhost:4200/auth/{callback,logout}` with `AllowedPattern: "^(https://.+|http://localhost:4200/.*)$"`, without gating `localhost` on `IsDev` (unlike API Gateway CORS in `services-template.yaml` L60–L63).
- `deploy.sh` (L152–L162) deploys `core` on pass 1 with `http://localhost:4200` regardless of `$ENV`, leaving `staging`/`prod` temporarily pointed at plaintext HTTP localhost if pass 2 is interrupted.

#### `[MED-4]` Broad Wildcards in CloudFront Content Security Policy (`connect-src` & `img-src`)
- `backend/infrastructure/sam/template.yaml` (L234):
  - `connect-src` allows `https://*.execute-api.${AWS::Region}.amazonaws.com` and `https://*.auth.${AWS::Region}.amazoncognito.com` (any attacker-owned API Gateway or Cognito domain in the same region).
  - `img-src 'self' data: https:;` permits arbitrary external `https:` image origins (enabling tracking pixels or URL exfiltration if untrusted markdown/HTML is ever rendered).

#### `[LOW-1]` Minor SAM Template Hardening Gaps
1. **Confused-deputy `aws:SourceArn`**: `ExchangeRateFetchDlqPolicy` (`services-template.yaml` L1174–L1190) restricts only `aws:SourceAccount` without `aws:SourceArn`.
2. **S3 TLS enforcement & logging**: `FamilyLedgerSpaBucketPolicy` (`template.yaml` L245–L261) lacks a `Deny` for `aws:SecureTransport: false`; CloudFront and HTTP API access logging + WAF are not configured for `prod`.
3. **Cognito Threat Protection**: `CognitoAdvancedSecurityMode` (`template.yaml` L36–L40) defaults to `AUDIT` for all environments rather than enforcing `ENFORCED` in `prod`, and `RequireSymbols` is `false` (L123).
4. **Log Group Retention**: Lambda `AWS::Logs::LogGroup` resources with `RetentionInDays` are not declared, resulting in indefinite log retention and orphaned log groups on stack deletion.

---

### 2.3 Deployment Scripts & Documentation

#### `[MED-5]` Transient Overwrite of Git-Tracked `environment.prod.ts` + Unescaped Interpolation
- `deployment/scripts/bash/deploy-spa.sh` (L40–L70) and `deploy-spa.ps1` (L35–L66) overwrite git-tracked `frontend-web/src/environments/environment.prod.ts` with live AWS IDs during `pnpm build`, relying on `trap restore_env EXIT` / `finally { git checkout }`.
- An abrupt `SIGKILL`, OOM kill, or terminal crash leaves live production AWS identifiers modified in a tracked file; stack parameters (`$callback_url`, `$logout_url`) are also interpolated into single-quoted TypeScript literals without character validation/escaping.

#### `[MED-6]` Sprint 6 Drift in Scripts & Runbook Grants
- `deployment/scripts/bash/env.sh` (L47) and `env.ps1` (L54–L56) omit `recurring_events` from `HH_LAMBDA_BINARIES` (13 instead of 14 binaries).
- `deploy.sh` (L261–L286) and `deploy.ps1` (L279–L304) omit `recurring-sweep` and `recurring-events` from `step_checks`.
- `deployment/aws-deployment-and-teardown.md` (L534–L540) grants only `SELECT, INSERT` on `recurring_payment_records` and `goal_contributions`, whereas `deploy.{sh,ps1}` grant `SELECT, INSERT, UPDATE` (required by Sprint 6 B0/B1). Running the runbook SQL verbatim causes `42501 permission denied` in `recurring_events`.

#### `[LOW-2]` Script Hygiene (`eval`, Temp Files, Admin Token TTL)
- `deployment/scripts/bash/env.sh` (L157) uses `eval` in `hh_show_session` where `printenv "$v"` suffices.
- `deployment/scripts/powershell/cognito-client.ps1` (L102) and `smoke-tests.md` (L44–L45) write Cognito client JSON to predictable filenames in `[IO.Path]::GetTempPath()`.
- `deploy.sh` (L191) and `deploy.ps1` (L206–L207) generate a `dsql:DbConnectAdmin` token with `--expires-in 3600` (1 hour) for a ~5-second grant block (`300` seconds suffices).

#### `[LOW-3]` Smoke-Test Runbook Password & Non-Trapped Auth Flow Toggle
- `deployment/smoke-tests.md` (L28–L109) hardcodes `$TEST_PASS = "HomeHarmony#Dev2026"` for `smoke-alice@example.com` / `smoke-bob@example.com` and temporarily enables `ALLOW_ADMIN_USER_PASSWORD_AUTH` without a `try/finally` or `trap` revert or `$ENV == "dev"` guard.

#### `[LOW-4]` Generated `.env.{env}` Defaults `DATABASE_URL` to `admin`
- `deploy.ps1` (L265), `aws-deployment-and-teardown.md` (L663), and `backend/.env.example` (L22) write `DATABASE_URL=postgres://admin@...` without setting `DSQL_USER=familyledger_app`, encouraging local debugging against `admin`.

---

### 2.4 Application & Auth Boundaries

#### `[HIGH-3]` `cognito_pre_signup` Deletes Legitimate Non-`Confirmed` Native Users
- `backend/lambdas/cognito_pre_signup/src/cognito_adapter.rs` (L90–L95) maps `UserStatusType` to booleans `is_confirmed` (`Confirmed`) and `is_external_provider` (`ExternalProvider`).
- `policy.rs` (L175–L188) runs `delete_unconfirmed_user` whenever `!user.is_confirmed && !user.is_external_provider`.
- **Impact**: A legitimate native user in `ResetRequired`, `Compromised` (flagged by Cognito Advanced Security), `ForceChangePassword`, or `Archived` status has both flags `false`. A Google sign-in with that email invokes `AdminDeleteUser`, permanently destroying the user's Cognito `sub` and MFA config and orphaning their DSQL `family_members` records.

#### `[MED-7]` `exchange_rate_fetcher` Unbounded HTTP Body & Unvalidated Override Scheme
- `backend/infrastructure/src/exchange_rates/mod.rs` (L59–L95) enforces a 10-second timeout but reads `response.text().await` without a byte-size cap (OOM risk on compromised/misconfigured upstream), uses default `reqwest` redirects (allows HTTPS $\rightarrow$ HTTP downgrade), and `lambdas/exchange_rate_fetcher/src/main.rs` does not validate `https://` on `EXCHANGE_RATE_*_BASE_URL`.

#### `[LOW-5]` SPA Return-URL & Token Validation Hardening
- `frontend-web/src/app/core/auth/utils/token-validator.ts` (L54–L59) blocks `//evil.com` in `sanitizeReturnUrl` but should also reject `/\evil.com` and control characters.
- `frontend-web/src/app/core/auth/services/auth.ts` (L43–L118) can add OIDC `nonce` + `iss` validation on ID tokens, and `FamilyLedgerWebAppClient` in `template.yaml` can enable `RefreshTokenRotation`.

---

## 3. Verified Strong Security Controls

- **Zero-Trust Multi-Tenancy & RBAC**: `backend/api/src/auth.rs` reads `UserIdentity` solely from API Gateway's verified JWT authorizer context (`token_use == "id"` requires `email_verified == "true"`), validates `X-Family-Id` UUID v4 format, verifies active DSQL membership, and enforces declarative `*_ROUTE_POLICIES`.
- **Scoped Frontend Interceptors**: `frontend-web/src/app/core/http/utils/api-route-scope.ts` checks URL delimiter boundaries (`''`, `'/'`, `'?'`) before attaching `Authorization: Bearer` or `X-Family-Id`, preventing credential leakage to lookalike origins.
- **Least-Privilege Runtime Pool Guard**: `backend/infrastructure/src/db/pool.rs` (`resolve_service_dsql_url`) rejects `"admin"` case-insensitively at startup on all runtime Lambdas and redacts credentials/query strings via `sanitize_endpoint_for_log`.
- **SQL Injection & Rust Safety**: `unsafe_code = "forbid"`, `unwrap_used = "deny"`, `expect_used = "deny"`, `#[serde(deny_unknown_fields)]` on request DTOs, and 100% parameterized `sqlx` queries.

---

## 4. Phased Remediation Plan

| Phase | Findings | Door Type | Requires Live AWS / Force-Push? |
| :--- | :--- | :--- | :--- |
| **Phase 1 — App & Auth Security Fixes** | `HIGH-3`, `MED-7`, `LOW-5` | Two-Way Door | No (local Rust + Vitest tests) |
| **Phase 2 — Ignore Files, SAM Hardening & IAM/DSQL Isolation** | `HIGH-2`, `MED-1`, `MED-2`, `MED-3`, `MED-4`, `LOW-1` | Two-Way Door (templates) / Deploy-time | `sam validate --lint` locally; live deploy later |
| **Phase 3 — Deployment Scripts & Runbook Hardening** | `MED-5`, `MED-6`, `LOW-2`, `LOW-3`, `LOW-4` | Two-Way Door | No (script lint/dry-run locally) |
| **Phase 4 — Git History Scrub (Pre-Public Gate)** | `HIGH-1` | **One-Way Door** | **Yes** (`git-filter-repo` + force-push + re-clone) |

### Open Human Decisions Before Execution
1. **`HIGH-2` scope**: Isolate `exchange_rate_fetcher` (`familyledger_fx_writer`) + separate SQS worker role (recommended), or split every HTTP microservice into its own DSQL role too?
2. **`MED-2` (`GoogleClientSecret`)**: Migrate `template.yaml` to a Secrets Manager dynamic reference now, or defer until Google IdP is actively configured?
3. **`HIGH-1` timing**: Execute Phases 1–3 now and schedule Phase 4 (`git-filter-repo`) as a dedicated pre-public-release task?

---

### Phase 1 — Application & Auth Boundary Fixes (`backend/` & `frontend-web/`)

1. **`HIGH-3` (`cognito_pre_signup`)**:
   - Replace `is_confirmed`/`is_external_provider` in `policy.rs` and `cognito_adapter.rs` with an explicit `CognitoUserStatus` enum.
   - Restrict `purge_unconfirmed_stubs` strictly to `CognitoUserStatus::Unconfirmed && !email_verified`; fail closed with `PreSignUpError::AccountRequiresRecovery` for `ResetRequired`, `Compromised`, `ForceChangePassword`, `Archived`, and `Other`.
   - Escape `\` and `"` in `list_users` filter and fail closed if `pagination_token().is_some()`.
   - Add unit tests for all non-`Unconfirmed` statuses.
2. **`MED-7` (`exchange_rate_fetcher` & `infrastructure/src/exchange_rates/`)**:
   - Cap HTTP response bodies at `1 MiB` via streaming `chunk()` reads.
   - Configure custom `reqwest::redirect::Policy` rejecting HTTPS $\rightarrow$ HTTP downgrades (max 3 hops).
   - Validate `https://` scheme on `EXCHANGE_RATE_BNM_BASE_URL` / `EXCHANGE_RATE_FRANKFURTER_BASE_URL` in `main.rs`.
   - Add unit tests for oversized-body and downgrade-redirect rejection.
3. **`LOW-5` (`frontend-web` auth)**:
   - Reject `/\...` and control characters in `sanitizeReturnUrl` (`token-validator.ts`).
   - Add OIDC `nonce` generation/verification in `AuthService` and `parseAndValidateIdToken`.
   - Add unit tests in `frontend-web`.
4. **Verification Gate**: `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, `pnpm lint && pnpm test && pnpm build`.

### Phase 2 — Ignore Files, SAM Hardening & IAM/DSQL Isolation

1. **`MED-1`**: Add `.env`, `.env.*`, `!.env.example`, `.aws-resources.md` to `documentation/.gitignore`; add `.aws-resources.md` and `src/environments/environment.deploy.local.ts` to `frontend-web/.gitignore`; add `**/.aws-resources.md` to umbrella `.antigravityignore`.
2. **`HIGH-2`**:
   - Add dedicated `FamilyLedgerFxFetcherRole` + `DsqlFxUser` (`familyledger_fx_writer`) in `data-stream-template.yaml` / `services-template.yaml`, granted only `SELECT, INSERT ON TABLE exchange_rates` and `sqs:SendMessage` on `ExchangeRateFetchDeadLetterQueue`.
   - Separate SQS consumer policies onto dedicated worker role(s) so HTTP-facing Lambdas cannot poll/delete SQS event queues.
3. **`MED-2`, `MED-3`, `MED-4`, `LOW-1`**:
   - Add CloudFormation `Rules:` in `template.yaml` rejecting `http://localhost*` callbacks in `staging`/`prod` and tighten `AllowedPattern`.
   - Narrow CloudFront CSP: `img-src 'self' data:` and exact Cognito Hosted UI origin in `connect-src`.
   - *(If approved)* Replace plaintext `GoogleClientSecret` parameter with Secrets Manager dynamic reference.
   - Add `aws:SourceArn` to `ExchangeRateFetchDlqPolicy`, add `aws:SecureTransport: false` deny to `FamilyLedgerSpaBucketPolicy`, default `CognitoAdvancedSecurityMode` to `ENFORCED` outside `dev`, enable `RefreshTokenRotation`, and declare explicit `AWS::Logs::LogGroup` resources with `RetentionInDays`.
4. **Verification Gate**: `sam validate -t <template> --lint` on all 3 templates.

### Phase 3 — Deployment Scripts & Runbook Hardening

1. **`MED-5`**: Add a `deploy` build configuration in `frontend-web/angular.json` pointing at gitignored `src/environments/environment.deploy.local.ts`; update `deploy-spa.{sh,ps1}` and `aws-deployment-and-teardown.md` to validate output characters and write only the gitignored file.
2. **`MED-6`**: Add `recurring_events` to `HH_LAMBDA_BINARIES`, add `recurring-sweep`/`recurring-events` to `step_checks`, add `familyledger_fx_writer` bootstrap to `step_grants`, and sync `aws-deployment-and-teardown.md` Step 5 grants (`recurring_payment_records`, `goal_contributions`).
3. **`LOW-2`, `LOW-3`, `LOW-4`**: Replace `eval` in `env.sh`; use randomized temp filenames in `cognito-client.ps1`; reduce admin DSQL token TTL to `300s`; use ephemeral random passwords + `try/finally`/`trap` revert + `$ENV == "dev"` guard in `smoke-tests.md`; default `.env.{env}` `DATABASE_URL` to `familyledger_app`.

### Phase 4 — Git History Scrub (**One-Way Door**, Pre-Public Gate)

> Requires coordinated force-push (`git push --force-with-lease --all --tags`) and fresh re-clones on all workstations.

1. Back up bare mirrors of `backend` and `documentation` locally.
2. Verify all historical dev AWS resources (`4bub****v7m`, `us-e****Ul2F`, `us-e****NamX`, `lqnz****`, `49yj****`) are deleted or rotated.
3. Run `git filter-repo` on `backend` (remove `.env.dev` from history + `--replace-text` for masked IDs) and `documentation` (`--replace-text` for Account ID, DSQL endpoint, Cognito pool, SPA bucket).
4. Re-run full-history regex scan across all repos to confirm `0` matches.
5. Enable GitHub Secret Scanning + Push Protection (and/or local `gitleaks` pre-commit hook).
