# Running Decision Log

Chronological summary complementing formal Architecture Decision Records in [`documentation/decisions/`](../../decisions/README.md).

---

## 2026-06-16 — Core Stack & Workspace Foundations (`ADR-0001` – `ADR-0005`)
- **Decisions**: Adopt Amazon Aurora DSQL (`0001`), enforce keyset pagination with UUID v7 (`0002`), organize Rust backend with Clean Architecture / DDD (`0003`), use independent Git repositories under the `home-harmony/` umbrella (`0004`), and mandate `rust_decimal::Decimal` for all money (`0005`).
- **See**: [`0001`](../../decisions/0001-aurora-dsql-serverless-db.md) – [`0005`](../../decisions/0005-decimal-precision-money.md)

## 2026-08-26 — Domain Model: Balances, Loans, Multi-Family & Budgets (`ADR-0006` – `ADR-0016`)
- **Decisions**: Separate monthly account balance snapshots (`0006`), extensible loan kinds (`0007`), `LoanPayment` child entity enforcing principal+interest split (`0008`), EventBridge loan ledgerization (`0009`), loan-bound insurance in `DebtServiceCost` (`0010`), multi-family membership via verified `X-Family-Id` (`0011`), immutable ledger via `Reversal` amendments (`0012`), Owner budget approval flow (`0013`), credit card link to loan (`0014`), multi-currency live FX & dual-amount transfers (`0015`), and pluggable FX providers (`0016`).
- **See**: [`0006`](../../decisions/0006-account-balance-snapshot.md) – [`0016`](../../decisions/0016-pluggable-exchange-rate-providers.md)

## 2026-09-05 — Direct EventBridge Event Publishing (`ADR-0017`)
- **Decision**: Publish domain events directly to Amazon EventBridge and remove Kinesis Data Streams to keep idle cost at `$0.00`.
- **Alternatives rejected**: Kinesis Data Streams CDC pipeline (fixed hourly shard cost).
- **See**: [`0017-cdc-and-event-publishing-strategies.md`](../../decisions/0017-cdc-and-event-publishing-strategies.md)

## 2026-11-14 — AI-Native Modular Platform & SDUI (`ADR-0018`)
- **Decision**: Adopt phased Dual-Surface (`REST + MCP`) architecture with a 3-tier `$0`-first cost funnel (`AI = OFF` MVP) and typed SDUI action cards backed by AWS Bedrock only on explicit user trigger.
- **Alternatives rejected**: Chat-first always-on LLM orchestrator; full backend-generated UI everywhere.
- **See**: [`0018-ai-native-modular-platform-and-sdui.md`](../../decisions/0018-ai-native-modular-platform-and-sdui.md)

## 2026-11-20 — Declarative Behavior Specifications & AI-First Optimization (`ADR-0019`)
- **Decision**: Introduce self-contained `backend/specs/` (Formats `T`/`U`/`P`) with human-owned `Approved` status, 4 automated CI guardrails in `backend/domain/tests/spec_traceability.rs` (blocking tests on `Draft` rules, `Origin: observed` approvals, and open-question approvals), blind test generation, and 7 zero-overlap skills across `documentation/` and `backend/`.
- **See**: [`0019-declarative-test-specifications.md`](../../decisions/0019-declarative-test-specifications.md)

## 2026-11-24 - Option B2 3-Stack SAM Layout (`core` + `data` + `services`)
- **Decision**: Split AWS SAM into three stacks with a one-way import DAG (`services` -> `core` & `data`): `core` (Cognito, S3, CloudFront), `data` (EventBridge bus, IAM roles, migrate runner), `services` (HTTP API + Lambdas). `FamilyLedgerApi` moved from `core` to `services`; `core` is deployed first to avoid two API Gateways and invoke-URL churn.
- **See**: [`backend/infrastructure/sam/README.md`](../../../backend/infrastructure/sam/README.md) and [`0020-atomic-aggregate-update-port.md`](../../decisions/0020-atomic-aggregate-update-port.md) (*`Accepted`*: atomic `update` port + snapshot-diff writes on Aurora DSQL).

## 2026-11-26 — Angular Web SPA Architecture, `spartan/ui` & Cognito PKCE (`ADR-0021`)
- **Decision**: Build `frontend-web/` with Angular (standalone/signals/zoneless-ready), **`spartan/ui` 1.0 + Tailwind CSS**, **Cognito Hosted UI (OAuth 2.0 Authorization Code + PKCE)** sending `IdToken` (`email_verified == true`) + `X-Family-Id`, and **EN + RU i18n** with a typed RFC 9457 `error.code` dictionary compliant with CloudFront strict CSP.
- **Alternatives rejected**: Sub-1.0 lightweight Angular UI libraries lacking charts (`Guild of Gleks UI`, `ng-oat`, `Frakton NG`, `eagami/ui`, `Revo UI`); heavyweight suites + custom SRP auth screens in Sprint 2.
- **See**: [`0021-angular-spa-architecture-and-ui-library.md`](../../decisions/0021-angular-spa-architecture-and-ui-library.md) and [`0022-frontend-web-structure-and-styling.md`](../../decisions/0022-frontend-web-structure-and-styling.md).

## 2026-11-27 — Frontend Bounded-Context Slices, Suffixless Role Folders & 3-Layer CSS (`ADR-0022`)
- **Decision**: Organize `frontend-web/` into progressive DDD bounded-context slices (`core/` $\leftarrow$ `shared/` $\leftarrow$ `features/<context>/`), Angular 20+ suffixless filenames inside explicit role folders (`pages/`, `components/`, `services/`, `stores/`, `guards/`, `interceptors/`, `pipes/`, `models/`, `utils/`), multi-file non-trivial components with 3-layer styling (`spartan/ui` primitives $\rightarrow$ `@layer components` `.fl-*` $\rightarrow$ component native CSS + OKLCH `var(--*)`), and a symmetric `frontend-web/.ai/` rules/skills structure.
- **See**: [`0022-frontend-web-structure-and-styling.md`](../../decisions/0022-frontend-web-structure-and-styling.md).

## 2026-11-27 — Sprint 3 Phase 0 Domain & Accounting Alignment (`P0-1` – `P0-13`)
- **Decisions**:
  - Rename `Role::Other` (`'other'`) end-to-end to **`Role::Guest`** (`'guest'`, UI `"Guest"` / `«Гость»`) across Ubiquitous Language, specs, Aurora DSQL constraints, Rust backend, and Angular SPA.
  - Propagate `member_id` into `MemberAccess` / `AuthClaims` and enrich `GET /profile/families` with `member_id` + `permissions`.
  - Keep `original.deleted_at = NULL` on `TransactionAmendment` (`ADR-0012`) and swap both accounts and dual amounts on cross-currency `Reversal` rows so `ADR-0006` snapshot balance derivation never double-negates or mixes currencies; derive deterministic SHA-256 companion `idempotency_key`s for `Reversal` rows.
  - Add `SignedMoney` (signed balances/snapshots/`FXSpread`), `PositiveMoney` (`> 0` transaction amounts), and immutable `opening_balance` on `payment_accounts`; seed global system `ledger_categories` (`family_id IS NULL`) via an idempotent Rust step in `migrate_runner` (zero DML in `.sql` migrations).
- **See**: [`sprint_3_plan.md`](../../roadmap/sprint-3/sprint_3_plan.md), [`0006`](../../decisions/0006-account-balance-snapshot.md), [`0011`](../../decisions/0011-multi-family-membership.md), and [`0012`](../../decisions/0012-immutable-ledger-transactions.md).


## 2026-12-02 — Watermarked Account Balance Snapshots & Sprint 3 Phase 1 Remediation (`ADR-0006`, `ADR-0012`, `ADR-0015`)
- **Decisions**:
  - Adopt **watermarked snapshots (`as_of = now - WATERMARK_LAG`, 6 minutes) + async full-ledger rebuild** (`ADR-0006`): `current_balance` reads the latest snapshot and applies `(a) occurred_at > C`, `(b) occurred_at <= C AND created_at > as_of`, and `-(c) occurred_at <= C AND created_at <= as_of AND deleted_at > as_of` inside one `BEGIN READ ONLY` transaction; backdated writes are allowed in any month with zero locks.
  - Deploy a dedicated `backend/lambdas/snapshot_worker` Lambda triggered by EventBridge → **Standard SQS queue + DLQ** (5s batching window, `ReportBatchItemFailures`; full-ledger rebuilds under `retry_on_occ` are idempotent and order-independent) plus month-end close and nightly sweep EventBridge schedules; event/sweep rebuilds clamp `from_month` to `max(from_month, earliest_existing_snapshot_month)`.
  - Update `20260616000005_create_account_balance_snapshots.sql` directly with `as_of TIMESTAMPTZ NOT NULL` while the application is not live.
  - Date `Reversal` entries on `original.occurred_at` with `original.category_id` preserved (`ADR-0012`); enforce single-shot soft-delete (`W1`/`W2`), own-account mutation authorization, and caller-checked idempotent replays; align `ADR-0015` to `UNIQUE (base_currency, quote_currency, fetched_at)` rate history.
- **See**: [`0006`](../../decisions/0006-account-balance-snapshot.md), [`0012`](../../decisions/0012-immutable-ledger-transactions.md), [`0015`](../../decisions/0015-multi-currency-live-exchange-rates.md), and [`sprint_3_phase1_review_fix_plan.md`](../../roadmap/sprint-3/sprint_3_phase1_review_fix_plan.md).

## 2026-12-10 — Sprint 5 Phase 0: Credit-Card Linking, FX Rates, `fx` Module (`ADR-0014`, `ADR-0016`, `ADR-0023`, `ADR-0025`)
- **Decisions**: Sprint 5 = 3 weeks (Debt Planner completion, ADR-0025 rollout, FX fetcher; Recurring/Budget/Goals → Sprint 6). Linked credit-card loans **derive** their balance from the card (`max(0, −card balance)`), link via `POST /loans/{id}/link` / `unlink` or `POST /loans` with `linked_account_id`; linked payments are all principal and flow into the card (`ADR-0014` rev.). `exchange_rates` keyed by `(provider, base, quote, rate_date)`; BNM + ECB both run; lookup direct → inverse → cross via MDL (`ADR-0016` amend.). New domain module `fx` (`shared_kernel` only); the HTTP provider trait stays in `infrastructure` (`ADR-0023` amend.). `_date` renames in all layers (`ADR-0025` D3).
- **See**: [`sprint_5_plan.md`](../../roadmap/sprint-5/sprint_5_plan.md), [`0014`](../../decisions/0014-credit-card-explicit-loan-link.md), [`0016`](../../decisions/0016-pluggable-exchange-rate-providers.md), [`0023`](../../decisions/0023-domain-crate-bounded-context-modules.md)

## 2026-12-14 — Sprint 5 Close-out
- **Decisions**: W0 (Sprint 4 close-out on `dev`) skipped, confirmed through the Sprint 5 deploy from zero. `fx/mod.rs` line-coverage threshold ≥ 95 % (measured 99.25 %). Sprint 5 closed and merged before browser checks 4–9: they run on `main` after the merge, and findings become Sprint 6 fixes. Real AWS identifiers stay out of `samconfig-*.toml` (placeholder; ids passed with `--parameter-overrides`). Carried to Sprint 6: ADR-0025 rollout to the other features, `/join` sign-up / Google OIDC decision, app-wide `--font-mono`, `LD-31` wording if not yet confirmed.
- **See**: [`sprint_5_plan.md`](../../roadmap/sprint-5/sprint_5_plan.md) §10–§12, [`deployment/scripts/`](../../deployment/scripts/README.md).

## 2026-12-14 — Sprint 6 Phase 0: decisions and ADR amendments
- **Decisions**: `S6-P0-1` … `-15` all A (4 weeks: all three contexts in the backend, Goals UI first to cut; three services `recurring_service`, `budget_service`, `planning_service`; recurring records and goal contributions reach the ledger through `ledger_events` like loan payments; errors and events split per context). Ledger rows created from those sources carry `source_type` / `source_id` and refuse direct amend / delete (A). Amendments accepted by the human: ADR-0023 (modules `recurring`, `budget`, `planning`; `SurplusReader`, `LoanLinkReader`), ADR-0010 (lookup port, same currency, schedules, monthly share; linked insurance is a cost, never applied to the loan balance), ADR-0013 (manual idempotent draft, seeding, envelope kind, home currency, TDS from the month's budget). All spec open questions answered as recommended. Notable answers:
  - **Budget:** approve and PUT return the full budget; TDS is `null` with `surplus_missing_pairs` when a rate is missing.
  - **Ledger:** rows from bills and goal contributions take the item's name as description.
  - **Planner:** the plan stores `extra_budget_source`, and a TDS-sourced plan is not stale when TDS moves.
  - **Missing rate in the planner:** `422 EXTRA_BUDGET_REQUIRED` with `missing_pairs`.

  The 144 `Draft` rules (`RC`, `BG`, `SG`, `FM-35..43`, `LD-34..50`, `LN-58..66`) and the 5 Proposed Revisions were approved as written. Each rule turns `Approved` with its tests, per slice.
- **See**: [`sprint_6_plan.md`](../../roadmap/sprint-6/sprint_6_plan.md) §5, [`0010`](../../decisions/0010-insurance-linked-recurring-payment.md), [`0013`](../../decisions/0013-budget-owner-approval-flow.md), [`0023`](../../decisions/0023-domain-crate-bounded-context-modules.md).

## 2026-12-15 — Expo for the Mobile App (`ADR-0026`, amends `ADR-0018`)
- **Decision**: Build the mobile app in `frontend-mobile/` with **Expo (React Native + TypeScript)** instead of Flutter. Deciding constraints: a resource-limited Windows development PC, no Mac, no store accounts yet, and a family audience. Expo needs almost no local tooling, builds Android and iOS in the cloud (EAS Build), ships JS-only fixes over the air (EAS Update) and keeps the client side on TypeScript with the ADR-0025 conventions. Baseline: Expo Router, Zod at the HTTP boundary, money as decimal strings, a separate public Cognito app client with PKCE (`expo-auth-session`), tokens in `expo-secure-store`. Distribution: APK / Firebase App Distribution first, Google Play and TestFlight later.
- **Alternatives rejected**: Flutter (heavier Windows toolchain, no iOS builds without a Mac, a third language); Kotlin / Compose Multiplatform; Capacitor or Tauri around the Angular SPA; PWA only.
- **See**: [`0026-expo-react-native-mobile-app.md`](../../decisions/0026-expo-react-native-mobile-app.md), [`0018`](../../decisions/0018-ai-native-modular-platform-and-sdui.md).
