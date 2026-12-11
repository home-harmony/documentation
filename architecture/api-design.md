# REST API Specification — FamilyLedger

All API endpoints are hosted via Amazon API Gateway HTTP API and secured with AWS Cognito JWT validation.

---

## 1. Authentication & Security Rules

1. **Bearer Token & Gateway Trust Boundary**: Every request must include `Authorization: Bearer <cognito_jwt>` in the HTTP headers.
   * API Gateway HTTP API validates the Cognito RS256 signature, `iss`, `exp`, and `aud`/`client_id` at the edge.
   * Production Rust Lambdas read verified claims from `requestContext.authorizer.jwt.claims` (never from raw unverified HTTP identity headers) and fail closed (`401 MISSING_CLAIMS`) if missing. Local/test execution uses `LocalJwtVerifier` (`jsonwebtoken`).
2. **User Identity, Token Policy (Option 2B) & Multi-Family Isolation**: 
   * `token_use == "access"` resolves [`UserIdentity`](../../backend/api/src/auth.rs) (`user_id` from `sub`, `email: None`) for both native and Google-federated users.
   * `token_use == "id"` is accepted **only** when `email_verified == "true"` (else `401 UNVERIFIED_EMAIL`), populating `email: Some(Email)`.
   * Onboarding/profile routes (`GET /profile/families`, `POST /families`, `POST /families/{id}/members`) extract `UserIdentity` without requiring `X-Family-Id`.
   * Multi-family workspace context is passed via the `X-Family-Id: <UUID v4>` request header for all family-scoped endpoints (`400 MISSING_FAMILY_ID` / `INVALID_FAMILY_ID` if absent, malformed, or not a UUID v4).
   * **Identifier versions are part of the contract**: every client-supplied ID — path parameter, query parameter, `X-Family-Id`, request body field, pagination cursor — must carry its type's UUID version (v7 for `TransactionId`/`SnapshotId`/`LoanPaymentId`/`PlanId`/`ExchangeRateId`, v4 for all other IDs). A well-formed UUID of the wrong version is rejected as malformed (`400 INVALID_<TYPE>_ID`, `INVALID_FAMILY_ID`, `INVALID_QUERY_PARAM`, `INVALID_CURSOR`, or `INVALID_JSON` for bodies), never looked up (so never `404`). The Cognito-issued `user_id` (`sub`) is exempt and accepts any version.
   * Authorization middleware verifies that `user_id` is an active (`deleted_at IS NULL`) member of `family_id` in Aurora DSQL (`BEGIN READ ONLY`) and resolves sealed [`AuthClaims`](../../backend/api/src/auth.rs) (`403 USER_NOT_IN_FAMILY` if not an active member) per ADR-0011.
   * **Send the Cognito ID token (`IdToken`), not the Access Token**: the API Gateway `CognitoJwtAuthorizer` (`services-template.yaml`) sets `JwtConfiguration.Audience` to the web client ID, and only ID tokens carry the `aud` claim. Access tokens (which carry `client_id`, not `aud`) are rejected at the gateway with `401` before the Lambda runs. The Lambda extractor still treats `email` as optional.
   * **CORS allow-list**: `X-Family-Id` is an allowed request header (alongside `Content-Type`, `Authorization`, `X-Amz-Date`, `X-Api-Key`). Allowed origins are the CloudFront URL exported by the `core` stack, plus `http://localhost:4200` in the `dev` environment only.
3. **Idempotency**: All state-modifying ledger/payment endpoints (`POST /transactions`, `POST /transactions/{id}/amend`, payments, contributions) require a client-generated `idempotency_key: UUID` (uniqueness scoped per `(family_id, idempotency_key)`). Repeating a request with an already-committed `(family_id, idempotency_key)` returns an idempotent `200 OK` / `201 Created` replay (emitting `0` duplicate EventBridge events) when the normalized request matches, or `409 IDEMPOTENCY_CONFLICT` when the payload differs **or the replaying caller is not the member who recorded the original** (never `403`, so the response does not reveal that the key exists). On `POST /transactions/{id}/amend`, the client's `idempotency_key` is stored on the `Corrected` entry and a deterministic SHA-256 companion UUID is derived for the `Reversal` entry.
4. **Pagination**: List endpoints use keyset pagination via opaque cursor tokens (`cursor=<base64>`) with `limit <= 50` enforced by `PageLimit`. `OFFSET` is strictly banned (ADR-0002).
5. **Ledger Immutability**: `PUT /transactions/{id}` is prohibited (`405 Method Not Allowed`, `METHOD_NOT_ALLOWED`). Transaction adjustments use the amendment pattern (`POST /transactions/{id}/amend`, ADR-0012).
6. **Error Responses (`application/problem+json` per RFC 9457) & Security Headers**: All error responses return RFC 9457 Problem Details containing `type`, `title`, `status`, `detail`, and a stable machine-readable `code` (e.g. `MISSING_CLAIMS`, `INVALID_CLAIMS`, `UNVERIFIED_EMAIL`, `MISSING_FAMILY_ID`, `INVALID_FAMILY_ID`, `USER_NOT_IN_FAMILY`, `INSUFFICIENT_ROLE`, `TOKEN_EXPIRED`, `MEMBER_ALREADY_EXISTS`) mapped in `api/src/errors.rs` and `api/src/auth.rs` for frontend localization, alongside `X-Content-Type-Options: nosniff` and `Cache-Control: no-store`.
7. **Contract Conventions ([ADR-0025](../decisions/0025-api-contract-and-typescript-dto-conventions.md))**: every endpoint below follows the ADR's wire rules: snake_case fields and query parameters, decimal-string money, UUID string IDs, `…_at` = RFC 3339 UTC timestamp and `…_date` = `YYYY-MM-DD`, lowercase extensible enums, every response key present (`null` / `[]`), unknown request fields rejected, verbs only as `POST` action sub-resources, and no version segment while the SPA is the only client. The Sprint 4 deviations were removed in Sprint 5 B0 (2026-12-10): loan dates are `opened_date` / `paid_date`, the plan flag is `has_negative_amortization`, and every service rejects unknown request fields with `400 INVALID_JSON`.

---

## 2. API Endpoints Catalog

### 2.1 User Profile & Workspaces
```http
GET    /profile/families                 # Authenticated user: list all families user belongs to (with role & display name)
```

### 2.2 Family & Membership
*(Note: `POST /families` and `POST /families/{id}/members` require only `Authorization: Bearer` (`UserIdentity`); all other routes below require `X-Family-Id` matching `{id}`.)*
```http
POST   /families                         # Authenticated user: creates a new family workspace (creator becomes Owner)
GET    /families/{id}                    # Any active member (Owner/Member/Child/Guest): get family workspace details and home currency
PUT    /families/{id}                    # Owner only: update family name or home currency
POST   /families/{id}/invites            # Owner only: generates invite link/token (payload includes optional permissions array for Role::Guest)
POST   /families/{id}/members            # Accept invite: adds authenticated user to family using invite token
GET    /families/{id}/members            # Any active member (Owner/Member/Child/Guest): list all active family members and roles
PATCH  /families/{id}/members/{mid}/role # Owner only: updates member role and/or custom permissions
DELETE /families/{id}/members/{mid}      # Owner only: soft-delete a family member (cannot remove Owner)
```

#### 2.2.1 Identity & Family Wire Contracts (`family_service`)

| Route | Auth Scope | Request Body | Success Response | Domain Events Emitted |
| :--- | :--- | :--- | :--- | :--- |
| `GET /profile/families` | `UserIdentity` | — | `200 OK` `{ items: [{ family: { id, name, home_currency }, membership: { member_id, role, permissions, display_name } }] }` | — |
| `POST /families` | `UserIdentity` | `{ name, home_currency, owner_display_name }` | `201 Created` `{ id, name, home_currency, owner_member_id, created_at }` | `FamilyCreated`, `MemberJoined` |
| `GET /families/{id}` | `AuthClaims` (`ViewFamilyWorkspace`) | — | `200 OK` `{ id, name, home_currency, created_at }` | — |
| `PUT /families/{id}` | `AuthClaims` (`ManageFamily`) | `{ name, home_currency }` | `200 OK` `{ id, name, home_currency, created_at }` | *(None — profile metadata update)* |
| `POST /families/{id}/invites` | `AuthClaims` (`ManageFamily`) | `{ role, permissions?: [], relationship?: string, ttl_hours?: i64 }` *(wire `role`: `"owner" \| "member" \| "child" \| "guest"`; `permissions`: `["record_own_transactions", "record_any_transaction", "view_all_transactions", "view_all_accounts", "manage_own_accounts", "view_loans", "view_budget", "view_reports"]`; `ttl_hours` default `168`h = 7 days, max `720`h = 30 days)* | `201 Created` `{ token, family_id, role, permissions, relationship, created_by, created_at, expires_at }` | `MemberInvited` |
| `POST /families/{id}/members` | `UserIdentity` | `{ token, display_name }` | `201 Created` `{ id, family_id, user_id, display_name, role, permissions, relationship, joined_at }` | `MemberJoined` |
| `GET /families/{id}/members` | `AuthClaims` (`ViewFamilyWorkspace`) | — | `200 OK` `{ items: [{ id, family_id, user_id, display_name, role, permissions, relationship, joined_at }] }` *(active `deleted_at IS NULL` only)* | — |
| `PATCH /families/{id}/members/{mid}/role` | `AuthClaims` (`ManageFamily`) | `{ role, permissions?: [] }` | `200 OK` `{ id, family_id, user_id, display_name, role, permissions, relationship, joined_at }` | `MemberRoleChanged` *(0 events on no-op)* |
| `DELETE /families/{id}/members/{mid}` | `AuthClaims` (`ManageFamily`) | — | `204 No Content` | `MemberRemoved` |

**Key RFC 9457 Error Codes (`application/problem+json`)**:
- **Auth / Context (`api/src/auth.rs`)**: `401 MISSING_CLAIMS`, `401 INVALID_CLAIMS`, `401 UNVERIFIED_EMAIL`, `400 MISSING_FAMILY_ID`, `400 INVALID_FAMILY_ID`, `403 USER_NOT_IN_FAMILY`, `403 FAMILY_ID_MISMATCH`, `403 INSUFFICIENT_ROLE`.
- **Request / Infrastructure (`api/src/errors.rs`)**: `400 INVALID_JSON` *(malformed JSON, unknown enum values for `role`/`permissions`, or malformed / wrong-version body UUIDs)*, `400 INVALID_MEMBER_ID` *(non-UUID or non-v4 `{mid}` path parameter)*, `400 INVALID_CURSOR` / `400 INVALID_QUERY_PARAM`, `405 METHOD_NOT_ALLOWED`, `500 INTERNAL_ERROR` *(sanitized generic `detail`; real cause logged via `tracing::error!`)*.
- **Domain / Lifecycle (`api/src/errors.rs`)**: `404 FAMILY_NOT_FOUND`, `404 MEMBER_NOT_FOUND`, `404 INVITE_TOKEN_NOT_FOUND`, `409 TOKEN_ALREADY_USED`, `409 MEMBER_ALREADY_EXISTS`, `409 DUPLICATE_OWNER`, `409 CANNOT_REMOVE_OWNER`, `410 FAMILY_DELETED`, `410 TOKEN_EXPIRED`, `422 INVALID_FAMILY_NAME` / `INVALID_DISPLAY_NAME` / `INVALID_CURRENCY_CODE` / `INVALID_EMAIL` / `INVALID_RELATIONSHIP` / `INVALID_INVITE_TTL` / `INVARIANT_VIOLATION`.
- **Concurrency Semantics (`ADR-0020`, Accepted)**: Mutating family operations execute atomically with OCC retries; concurrent redemption of the same invite token yields one `201 Created` and `409 TOKEN_ALREADY_USED` for losing callers, and concurrent joins by the same user with distinct tokens yield one `201 Created` and `409 MEMBER_ALREADY_EXISTS` (never `500 INTERNAL_ERROR`).

### 2.3 Payment Accounts (`accounts_service`)
```http
GET    /accounts?include_deleted=false   # Requires ViewAllAccounts (sees all active) or ManageOwnAccounts (sees own); optional ?include_deleted=true includes soft-deleted accounts; else 403 INSUFFICIENT_ROLE
POST   /accounts                         # Requires ManageOwnAccounts: register credit_card / debit_card / cash / bank_account
GET    /accounts/{id}                    # Account owner (ManageOwnAccounts) or ViewAllAccounts: details + derived SignedMoney current_balance (exact per ADR-0006 watermark formula; 410 ACCOUNT_DELETED if soft-deleted)
PUT    /accounts/{id}                    # Account owner (ManageOwnAccounts) or Family Owner: update name / credit_limit / last_four / bank_name / color / included_in_budget
DELETE /accounts/{id}                    # Account owner (ManageOwnAccounts) or Family Owner: soft-delete account
GET    /accounts/{id}/snapshots          # Account owner (ManageOwnAccounts) or ViewAllAccounts: monthly closing balance history (AccountBalanceSnapshots; 410 ACCOUNT_DELETED if soft-deleted)
```

#### 2.3.1 Payment Accounts Wire Contracts (`accounts_service`)

| Route | Auth Scope | Request Body / Query | Success Response | Domain Events Emitted |
| :--- | :--- | :--- | :--- | :--- |
| `GET /accounts` | `ViewAllAccounts \| ManageOwnAccounts` | Optional `?include_deleted=true\|false` *(default `false`: active `deleted_at IS NULL` only; `true` includes soft-deleted accounts so historical ledger views can resolve closed accounts without changing default active portfolio behavior)* | `200 OK` `{ items: [AccountResponse] }` *(includes `deleted_at: ISO8601 \| null` and derived `current_balance: { amount: "-120.50", currency: "USD" }`)* | — |
| `POST /accounts` | `ManageOwnAccounts` | `{ name, kind, currency, opening_balance?: string, credit_limit?: string, last_four?: string, bank_name?: string, color?: string, included_in_budget?: bool, owner_member_id?: UUID }` *(only `Role::Owner` may specify another active `owner_member_id`; `credit_limit` allowed strictly when `kind == "credit_card"` and must be `> 0` — omit it (or send `null` on `PUT`) for "no limit")* | `201 Created` `AccountResponse` | `AccountRegistered` |
| `GET /accounts/{id}` | `ViewAllAccounts \| ManageOwnAccounts` (own) | — | `200 OK` `AccountResponse` *(soft-deleted accounts return `410 ACCOUNT_DELETED`, matching `GET /families/{id}` `410 FAMILY_DELETED` and `Slice U2` recovery)* | — |
| `PUT /accounts/{id}` | Account owner (`ManageOwnAccounts`) or `Role::Owner` | `{ name, credit_limit?: string \| null, last_four?: string \| null, bank_name?: string \| null, color?: string \| null, included_in_budget: bool }` *(`currency`, `kind`, `owner_member_id`, and `opening_balance` are immutable)* | `200 OK` `AccountResponse` | *(None)* |
| `DELETE /accounts/{id}` | Account owner (`ManageOwnAccounts`) or `Role::Owner` | — | `204 No Content` | *(None)* |
| `GET /accounts/{id}/snapshots` | `ViewAllAccounts \| ManageOwnAccounts` (own) | Query: `?limit=24&cursor=...` | `200 OK` `{ items: [{ id, account_id, year_month, closing_balance: { amount, currency }, as_of, computed_at }], next_cursor, has_more }` *(historical values are **eventually consistent**: after a backdated record/amend/delete they are rebuilt asynchronously by `snapshot_worker`, typically within seconds, at worst by the nightly sweep; `current_balance` on the account is always exact — ADR-0006)* *(soft-deleted accounts return `410 ACCOUNT_DELETED`, matching `GET /families/{id}` `410 FAMILY_DELETED` and `Slice U2` recovery)* | — |

**`AccountResponse` Schema**: `{ id: UUID, family_id: UUID, owner_member_id: UUID, name: string, kind: "credit_card" | "debit_card" | "cash" | "bank_account", currency: string, opening_balance: { amount, currency }, current_balance: { amount, currency }, credit_limit: { amount, currency } | null, last_four: string | null, bank_name: string | null, color: string | null, included_in_budget: bool, created_at: ISO8601, deleted_at: ISO8601 | null }`.

**Accounts Error Codes**: `400 INVALID_ACCOUNT_ID`, `400 INVALID_CURSOR`, `400 INVALID_PAGE_LIMIT`, `400 INVALID_QUERY_PARAM`, `404 ACCOUNT_NOT_FOUND`, `404 MEMBER_NOT_FOUND` *(when `Role::Owner` specifies an unknown or soft-deleted `owner_member_id` on `POST /accounts`)*, `410 ACCOUNT_DELETED`, `422 INVALID_ACCOUNT_NAME`, `422 INVALID_BANK_NAME`, `422 INVALID_LAST_FOUR`, `422 INVALID_HEX_COLOR`, `422 CREDIT_LIMIT_NOT_ALLOWED`, `422 NON_POSITIVE_AMOUNT` *(`credit_limit <= 0`)*, `422 MONTH_NOT_CLOSED`.

### 2.4 Ledger & Categories (`ledger_service`)
```http
GET    /categories?kind=...&include_deleted=false # Requires any ledger view/record permission: list global system (family_id = null) + family custom categories; optional ?kind=income|expense|transfer and ?include_deleted=true
POST   /categories                                # Requires RecordAnyTransaction (Owner, Member, or Guest with flag): create custom family category
PUT    /categories/{id}                           # Requires RecordAnyTransaction: update custom family category (system categories return 409 CANNOT_MODIFY_SYSTEM_CATEGORY; soft-deleted return 410 CATEGORY_DELETED)
DELETE /categories/{id}                           # Requires RecordAnyTransaction: soft-delete custom family category (system categories return 409 CANNOT_MODIFY_SYSTEM_CATEGORY; soft-deleted return 410 CATEGORY_DELETED)
GET    /transactions?cursor=...&limit=50&category=...&account=...&kind=...&from=...&to=...&include_audit=false
POST   /transactions                              # Record income, expense, transfer, or cash_withdrawal (PositiveMoney > 0, idempotency_key); occurred_at may be in any month (no closed periods)
PUT    /transactions/{id}                         # Prohibited -> 405 METHOD_NOT_ALLOWED (ADR-0012)
POST   /transactions/{id}/amend                   # Atomic Reversal (occurred_at = original.occurred_at) + Corrected entry (client occurred_at) with amendment_of_id = {id}, original.deleted_at = NULL (ADR-0012)
DELETE /transactions/{id}                         # Soft-delete transaction (sets deleted_at = now() once; repeat -> 410 TRANSACTION_DELETED; already amended -> 409 TRANSACTION_ALREADY_AMENDED; loan payment -> 422 CANNOT_MUTATE_LOAN_PAYMENT; emits TransactionDeleted)
```

#### 2.4.1 Ledger & Categories Wire Contracts (`ledger_service`)

| Route | Auth Scope | Request Body / Query | Success Response | Domain Events Emitted |
| :--- | :--- | :--- | :--- | :--- |
| `GET /categories` | `ViewAllTransactions \| RecordOwnTransactions \| RecordAnyTransaction` | Optional `?kind=income\|expense\|transfer` and optional `?include_deleted=true\|false` *(default `false`: active `deleted_at IS NULL` only; `true` includes soft-deleted custom categories, harmonizing with `GET /accounts?include_deleted=true` for historical ledger resolution)* | `200 OK` `{ items: [CategoryResponse] }` *(includes `deleted_at: ISO8601 \| null`)* | — |
| `POST /categories` | `RecordAnyTransaction` | `{ name, kind, icon?: string, color?: string }` | `201 Created` `CategoryResponse` | *(None)* |
| `PUT /categories/{id}` | `RecordAnyTransaction` | `{ name, icon?: string \| null, color?: string \| null }` *(`kind` immutable; system categories return `409 CANNOT_MODIFY_SYSTEM_CATEGORY`; soft-deleted custom categories return `410 CATEGORY_DELETED`)* | `200 OK` `CategoryResponse` | *(None)* |
| `DELETE /categories/{id}` | `RecordAnyTransaction` | — | `204 No Content` *(system categories return `409 CANNOT_MODIFY_SYSTEM_CATEGORY`; soft-deleted custom categories return `410 CATEGORY_DELETED`)* | *(None)* |
| `GET /transactions` | `ViewAllTransactions` (all) or `RecordOwnTransactions` (own recorded or touching own accounts); else `403` | `?cursor=<b64>&limit=1..50&category=<uuid>&account=<uuid>&kind=...&from=<iso>&to=<iso>&include_audit=bool` *(default `include_audit=false` hides superseded originals & `Reversal` rows)* | `200 OK` `{ items: [TransactionListItem], next_cursor, has_more }` where `TransactionListItem` = `TransactionResponse` fields + `is_amended: bool`, `can_amend: bool`, `can_delete: bool` *(cross-currency rows include `implied_rate: string` and `fx_spread: { amount, currency } \| null`; the three flags are computed for the **calling member** by the same domain guard as amend/delete (`LD-25`/`LD-26`); they are advisory: the mutation endpoints still enforce the rules and races still return `409`/`410`; `can_amend` covers only the original row, the corrected payload is validated on submit)* | — |
| `POST /transactions` | `RecordAnyTransaction` (any active account) or `RecordOwnTransactions` (own accounts only) | `{ kind: "income"\|"expense"\|"transfer"\|"cash_withdrawal", amount: { amount, currency }, destination_amount?: { amount, currency }, source_account_id?: UUID, destination_account_id?: UUID, category_id?: UUID, tags?: string[], description?: string, occurred_at: ISO8601, idempotency_key: UUID }` | `201 Created` (or `200 OK` on matching idempotent replay) `TransactionResponse` | `TransactionRecorded` *(`0` on replay)* |
| `PUT /transactions/{id}` | Any | Any | `405 Method Not Allowed` (`METHOD_NOT_ALLOWED`) | — |
| `POST /transactions/{id}/amend` | `RecordAnyTransaction` / `Role::Owner`, or `RecordOwnTransactions` (if `recorded_by == caller` **and** the caller owns every account touched by the original **and** by the corrected entry) | `{ kind, amount, destination_amount?, source_account_id?, destination_account_id?, category_id?, tags?, description?, occurred_at, idempotency_key: UUID }` | `201 Created` (or `200 OK` on matching replay) `{ reversal: TransactionResponse, corrected: TransactionResponse }` *(`reversal.occurred_at == original.occurred_at`; `corrected.occurred_at` = request value, any month; `LoanPayment` original → `422 CANNOT_MUTATE_LOAN_PAYMENT` for every caller, `LD-27`)* | `TransactionReversed`, `TransactionRecorded` *(`0` on replay)* |
| `DELETE /transactions/{id}` | `RecordAnyTransaction` / `Role::Owner`, or `RecordOwnTransactions` (if `recorded_by == caller` **and** the caller owns every account the transaction touches) | — | `204 No Content` *(already deleted → `410 TRANSACTION_DELETED`, nothing changes; already amended → `409 TRANSACTION_ALREADY_AMENDED`, `LD-16`; `LoanPayment` row → `422 CANNOT_MUTATE_LOAN_PAYMENT` for every caller, `LD-27`)* | `TransactionDeleted` |
| `GET /exchange-rates` | `ViewFamilyWorkspace` (every member) | `?base_currency=&quote_currency=&date=YYYY-MM-DD` *(`date` optional, default today UTC)* | `200 OK` `ExchangeRateResponse` (see §2.9; `422 EXCHANGE_RATE_UNAVAILABLE` with `missing_pairs`) | — |

*`fx_spread` (`LD-10`) compares against today's official rate (UTC), looked up with the same `FX-04` rule.*

**`CategoryResponse` Schema**: `{ id: UUID, family_id: UUID | null, is_system: bool, name: string, kind: "income" | "expense" | "transfer", icon: string | null, color: string | null, deleted_at: ISO8601 | null }`.

**`TransactionResponse` Schema**: `{ id: UUID, family_id: UUID, recorded_by: UUID, kind: "income" | "expense" | "transfer" | "cash_withdrawal" | "loan_payment" | "reversal", amount: { amount, currency }, destination_amount: { amount, currency } | null, source_account_id: UUID | null, destination_account_id: UUID | null, category_id: UUID | null, amendment_of_id: UUID | null, tags: string[], description: string | null, implied_rate: string | null, fx_spread: { amount, currency } | null, occurred_at: ISO8601, created_at: ISO8601, idempotency_key: UUID, deleted_at: ISO8601 | null }`.

**Ledger Error Codes**: `400 INVALID_TRANSACTION_ID`, `400 INVALID_CATEGORY_ID`, `400 INVALID_CURSOR`, `400 INVALID_PAGE_LIMIT`, `400 INVALID_QUERY_PARAM`, `404 ACCOUNT_NOT_FOUND`, `404 TRANSACTION_NOT_FOUND`, `404 CATEGORY_NOT_FOUND`, `405 METHOD_NOT_ALLOWED`, `409 IDEMPOTENCY_CONFLICT`, `409 TRANSACTION_ALREADY_AMENDED`, `409 CANNOT_MODIFY_SYSTEM_CATEGORY`, `410 TRANSACTION_DELETED`, `410 ACCOUNT_DELETED`, `410 CATEGORY_DELETED`, `422 NON_POSITIVE_AMOUNT`, `422 CURRENCY_MISMATCH`, `422 CROSS_CURRENCY_DESTINATION_REQUIRED`, `422 SAME_CURRENCY_DESTINATION_FORBIDDEN`, `422 SAME_ACCOUNT_TRANSFER`, `422 INVALID_CASH_WITHDRAWAL_ACCOUNTS`, `422 CATEGORY_KIND_MISMATCH`, `422 CANNOT_AMEND_REVERSAL`, `422 CANNOT_MUTATE_LOAN_PAYMENT`, `422 INVALID_CATEGORY_NAME`, `422 INVALID_CATEGORY_ICON`, `422 INVALID_HEX_COLOR`, `422 INVALID_TAG`, `422 TOO_MANY_TAGS`, `422 INVALID_DESCRIPTION`, `422 EXCHANGE_RATE_UNAVAILABLE` *(`GET /exchange-rates`, with `missing_pairs`)*. `INVALID_EXCHANGE_RATE` (`422`) is mapped for completeness; no route returns it today (it guards provider data inside the fetcher).

### 2.5 Debt Planner & Repayment Optimizer (`debt_planner_service`)

*Sprint 4 (`B0–B4, B6–B10`, [`sprint_4_plan.md`](../roadmap/sprint-4/sprint_4_plan.md)). ADR-0007, ADR-0008, ADR-0009 (revisions 2026-12-04 & 2026-12-08, amendments 2026-12-09 per [`sprint_4_implementation_decisions.md`](../roadmap/sprint-4/sprint_4_implementation_decisions.md)).*

```http
GET    /loan-kinds                                   # Debt read: list system standard loan kinds + family custom loan kinds (ADR-0007)
POST   /loan-kinds                                   # ManageLoans (Owner/Member): create a custom family loan kind
PUT    /loan-kinds/{id}                              # ManageLoans: rename a family kind (system kinds -> 409 CANNOT_MODIFY_SYSTEM_LOAN_KIND)
DELETE /loan-kinds/{id}                              # ManageLoans: soft-delete a family kind (loans keep their FK)
GET    /loans                                        # Debt read: list the family's non-deleted loans
POST   /loans                                        # ManageLoans: register a loan (with linked_account_id: register and link in one step, LN-57)
POST   /loans/repayment-plan/generate                # Debt read: compute one strategy + baseline and store it (LN-52)
GET    /loans/repayment-plan?strategy=…              # Debt read: newest stored plan for the strategy, with is_stale (LN-54)
GET    /loans/{id}                                   # Debt read: loan details + suggested_next_payment
PUT    /loans/{id}                                   # ManageLoans: edit mutable fields; status Active <-> Paused only
DELETE /loans/{id}                                   # ManageLoans: soft-delete loan
POST   /loans/{id}/link                              # ManageLoans: link a credit-card loan to a CreditCard account (LN-22)
POST   /loans/{id}/unlink                            # ManageLoans: unlink, freezing the derived balance (LN-27)
POST   /loans/{id}/payments                          # ViewLoans + ledger rights on payer account: record a payment (emits LoanPaymentRecorded)
GET    /loans/{id}/payments                          # Debt read: payment history (keyset, ADR-0002)
POST   /loans/{id}/payments/{payment_id}/reverse     # ViewLoans + ledger rights: reverse the latest non-reversed payment
```

*Route precedence*: the static `/loans/repayment-plan/generate` and `/loans/repayment-plan` routes must win over `/loans/{id}` (pinned by handler tests).

*Authorization (`S4-P0-6`)*: **Debt read** reuses `Role::assert_debt_access` / `FamilyMemberCapability::ViewLoans` (Owner/Member; Guest only with `ViewLoans`; Child denied → `403 INSUFFICIENT_ROLE`), enforced via `DEBT_ROUTE_POLICIES` in `api::auth` (the `debt_planner_service` router reads every route's policy from that table; a route missing from it fails closed). Writes to loans and kinds (`POST /loans`, `PUT /loans/{id}`, `DELETE /loans/{id}`, `POST /loans/{id}/link`, `POST /loans/{id}/unlink`, `POST /loan-kinds`, `PUT /loan-kinds/{id}`, `DELETE /loan-kinds/{id}`) require `FamilyMemberCapability::ManageLoans` (Owner/Member). Recording or reversing a payment (`POST /loans/{id}/payments`, `POST /loans/{id}/payments/{payment_id}/reverse`) requires `ViewLoans` plus ledger recording rights on the payer account via `ledger::authorize_account_recording(actor, account)` (`RecordAnyTransaction`, or `RecordOwnTransactions` and the caller owns the account — `LD-21`), allowing a `Guest([ViewLoans, RecordAnyTransaction])` or `Guest([ViewLoans, RecordOwnTransactions])` (on own account) to pay a family loan without granting loan edit/delete rights. Computing a plan is a read.

#### 2.5.1 Debt Planner Wire Contracts (`debt_planner_service`)

| Route | Auth Scope | Request Body / Query | Success Response | Domain Events Emitted |
| :--- | :--- | :--- | :--- | :--- |
| `GET /loan-kinds` | Debt read | `?include_deleted=true\|false` *(optional; default `false`)* | `200 OK` `{ items: [LoanKindResponse] }` *(system kinds ∪ the family's non-deleted kinds)* | — |
| `POST /loan-kinds` | `ManageLoans` | `{ name }` *(`code` is server-generated: `custom_` + 12 hex chars)* | `201 Created` `LoanKindResponse` | `LoanKindCreated` |
| `PUT /loan-kinds/{id}` | `ManageLoans` | `{ name }` | `200 OK` `LoanKindResponse` *(system kind → `409 CANNOT_MODIFY_SYSTEM_LOAN_KIND`; deleted kind → `410`)* | *(None)* |
| `DELETE /loan-kinds/{id}` | `ManageLoans` | — | `204 No Content` *(system kind → `409 CANNOT_MODIFY_SYSTEM_LOAN_KIND`; loans keep their FK and still show the kind name; a deleted kind cannot be chosen for new or edited loans → `410`)* | *(None)* |
| `GET /loans` | Debt read | `?include_deleted=true\|false` *(optional; default `false`)* | `200 OK` `{ items: [LoanResponse] }` | — |
| `POST /loans` | `ManageLoans` | `{ name, lender?: string, loan_kind_id: UUID, principal: { amount, currency }, current_balance?: { amount, currency }, linked_account_id?: UUID, annual_interest_rate_percent: string, monthly_payment: { amount, currency }, next_payment_date: date, payment_due_day?: 1..31, opened_date: date, expected_payoff_date?: date }` *(`payment_due_day` defaults to `next_payment_date.day()`; when given, `next_payment_date.day()` must equal `min(payment_due_day, last day of that month)` → else `422 INVALID_PAYMENT_DUE_DAY` (`LN-49`); all money in one currency → else `422 CURRENCY_MISMATCH`; `current_balance > 0` (`PositiveMoney`), `current_balance > principal` allowed for capitalized interest/penalties; without `linked_account_id`, `current_balance` is required → else `400 INVALID_JSON`. With `linked_account_id` (`LN-57`): `current_balance` must be omitted → else `422 LINKED_LOAN_BALANCE_DERIVED`, `loan_kind_id` must be the system `credit_card` kind → else `422 LOAN_KIND_NOT_LINKABLE`, the card is checked as on `POST /loans/{id}/link`, and the loan is registered and linked in one transaction; the response carries the derived balance)* | `201 Created` `LoanResponse` | `LoanRegistered` |
| `GET /loans/{id}` | Debt read | — | `200 OK` `LoanResponse` + `suggested_next_payment: { amount, principal_portion, interest_portion } \| null` *(interest = `round_half_even(balance × rate / 12, 2)`, rest principal; `null` when `PaidOff`/zero balance; `amount` capped at `principal_portion + interest_portion`; `410 LOAN_DELETED` if soft-deleted)* | — |
| `PUT /loans/{id}` | `ManageLoans` | `{ name, lender?, loan_kind_id, annual_interest_rate_percent, monthly_payment, next_payment_date, payment_due_day?: 1..31, expected_payoff_date?, status: "active" \| "paused" \| "paid_off" }` *(`principal`, currency and `opened_date` are immutable; `PaidOff` cannot be set or left by `PUT` → `409 INVALID_STATUS_TRANSITION`, but a `PaidOff` loan sent with `status: "paid_off"` accepts field edits (`LN-08`); `payment_due_day` omitted keeps the stored day when `next_payment_date` is unchanged and re-derives it otherwise, given → validated as on `POST` (`LN-49`); `loan_kind_id` is checked (`404`/`410`) only when it changes, so a loan on a soft-deleted kind stays editable (`LN-05`); `linked_account_id` → `400` unknown field (`LN-09`; link with `POST /loans/{id}/link`). Optional `current_balance` is accepted only to be refused on a linked loan → `422 LINKED_LOAN_BALANCE_DERIVED`; on an unlinked loan it stays an unknown field → `400` (`409 LOAN_NOT_LINKED` only if the loan was unlinked concurrently). On a linked loan, changing `loan_kind_id` → `422 LINKED_LOAN_KIND_LOCKED`; other fields stay editable (`LN-24`))* | `200 OK` `LoanResponse` | *(None)* |
| `DELETE /loans/{id}` | `ManageLoans` | — | `204 No Content` *(already deleted → `410 LOAN_DELETED`)* | *(None)* |
| `POST /loans/{id}/link` | `ManageLoans` | `{ account_id: UUID }` *(the loan must be of the system `credit_card` kind → else `422 LOAN_KIND_NOT_LINKABLE`, not deleted and `Active`, not linked → else `409 LOAN_ALREADY_LINKED`; the account must exist → `404 ACCOUNT_NOT_FOUND`, be active → `410 ACCOUNT_DELETED`, be a `CreditCard` → `422 ACCOUNT_NOT_CREDIT_CARD`, in the loan currency → `422 CURRENCY_MISMATCH`, and not linked to another non-deleted loan → `409 ACCOUNT_ALREADY_LINKED`; the card row is locked `FOR UPDATE`, so of two concurrent links of one card exactly one commits (`LN-22`, `LN-23`))* | `200 OK` `LoanResponse` *(`balance_source: "linked_account"`, `current_balance` derived)* | *(None)* |
| `POST /loans/{id}/unlink` | `ManageLoans` | — | `200 OK` `LoanResponse` *(`current_balance` frozen at the derived value at that moment, `balance_source: "manual"`; not linked → `409 LOAN_NOT_LINKED`; payments recorded while linked can no longer be reversed → `409 LINKED_PAYMENT_NOT_REVERSIBLE` (`LN-27`))* | *(None)* |
| `POST /loans/{id}/payments` | `ViewLoans` + ledger rights on `source_account_id` | `{ amount: { amount, currency }, principal_portion: { amount, currency }, interest_portion: { amount, currency }, source_amount?: { amount, currency }, paid_date: date, source_account_id: UUID, purpose: "installment" \| "extra", idempotency_key: UUID }` *(`amount` and the portions are in the loan currency; `source_amount` is what left the payer account, in its currency: required when the payer account is in another currency than the loan → else `422 CROSS_CURRENCY_SOURCE_AMOUNT_REQUIRED`, forbidden otherwise → `422 SAME_CURRENCY_SOURCE_AMOUNT_FORBIDDEN`, in another currency than the payer account → `422 CURRENCY_MISMATCH` (`LN-55`); part of the idempotency payload (`LN-56`); `purpose` required: an installment moves `next_payment_date` one anchored month, an extra payment never moves the schedule (`LN-18`); `paid_date` between `max(opened_date, latest non-reversed paid_date)` and tomorrow (UTC) → else `422 INVALID_PAYMENT_DATE` (`LN-50`))* | `201 Created` (or `200 OK` on matching idempotent replay) `LoanPaymentResponse` *(`ledger_status: "pending"` until the ledger row exists)* | `LoanPaymentRecorded`, `LoanPaidOff` if the balance reaches `0` *(`0` on replay)* |
| `GET /loans/{id}/payments` | Debt read | `?cursor=<b64>&limit=1..50` | `200 OK` `{ items: [LoanPaymentResponse], next_cursor, has_more }` | — |
| `POST /loans/{id}/payments/{payment_id}/reverse` | `ViewLoans` + ledger rights on the payment's `source_account_id` | — | `200 OK` `LoanPaymentResponse` *(reversal fields set; loan balance `+= principal_portion`, `next_payment_date` and `payment_due_day` restored from `prev_next_payment_date` / `prev_payment_due_day`, `PaidOff → Active`)* | `LoanPaymentReversed` |
| `POST /loans/repayment-plan/generate` | Debt read | `{ strategy: "avalanche" \| "snowball", extra_budget: { amount, currency } }` *(`extra_budget` in the family `home_currency`)* | `200 OK` `StoredRepaymentPlanResponse` *(computed and stored: every call inserts one `debt_repayment_plans` row with the `portfolio_hash` of its inputs (`LN-52`, `LN-53`); `is_stale: false`; the UI calls once per strategy)* | *(None)* |
| `GET /loans/repayment-plan` | Debt read | `?strategy=avalanche\|snowball` *(required; missing or unknown → `400 INVALID_QUERY_PARAM`)* | `200 OK` `StoredRepaymentPlanResponse` *(the newest plan stored for the strategy, as generated; `is_stale: true` when the `portfolio_hash` of the current portfolio differs from the stored one (`LN-54`); none stored → `404 PLAN_NOT_FOUND`)* | — |

**`LoanKindResponse` Schema**: `{ id: UUID, family_id: UUID | null, is_system: bool, code: string, name: string, deleted_at: ISO8601 | null }`.

**`LoanResponse` Schema**: `{ id: UUID, family_id: UUID, name: string, lender: string | null, loan_kind_id: UUID, loan_kind_name: string, principal: { amount, currency }, current_balance: { amount, currency }, annual_interest_rate_percent: string, monthly_payment: { amount, currency }, next_payment_date: date, payment_due_day: 1..31, opened_date: date, expected_payoff_date: date | null, status: "active" | "paused" | "paid_off", linked_account_id: UUID | null, balance_source: "manual" | "linked_account", created_at: ISO8601, deleted_at: ISO8601 | null }`. `annual_interest_rate_percent` is a decimal string (`"24.99"`); the database stores the fraction (`0.2499`, ADR-0008). `balance_source` is `"linked_account"` while `linked_account_id` is set: `current_balance` is then derived on every read as `max(0, −card balance)` from the card's ledger balance (`LN-25`), never stored, and the loan never becomes `PaidOff` from it; `suggested_next_payment` has `interest_portion` `0.00` (`LN-26`). Plans (`POST /loans/repayment-plan/generate`) use the same derived balance.

**`LoanPaymentResponse` Schema**: `{ id: UUID, loan_id: UUID, paid_date: date, amount: { amount, currency }, source_amount: { amount, currency } | null, principal_portion: { amount, currency }, interest_portion: { amount, currency }, remaining_balance: { amount, currency }, source_account_id: UUID, destination_account_id: UUID | null, recorded_by: UUID, purpose: "installment" | "extra", ledger_status: "pending" | "ledgerized" | "failed", linked_transaction_id: UUID | null, reversed_at: ISO8601 | null, reversed_by: UUID | null, reversal_transaction_id: UUID | null, idempotency_key: UUID, created_at: ISO8601 }`. `ledger_status` is `"failed"` when the reconciliation sweep gave up after `8` republishes (`LN-51`; operator runbook in [`aws-deployment-and-teardown.md` §4.8](../deployment/aws-deployment-and-teardown.md#48-debt-choreography-dlqs--reconciliation-sweep-operations-ledger_events--debt_events)), else `"ledgerized"` once `linked_transaction_id` is set, else `"pending"`; a failed reversal step shows `"failed"` with `reversed_at` set and `reversal_transaction_id == null`.

**`RepaymentPlanResponse` Schema**: `{ strategy: "avalanche" | "snowball", plan_currency: string, summary: PlanSummary, baseline: PlanSummary, interest_saved: MoneyDto, months_saved: i32, loan_summaries: [{ loan_id: UUID, payoff_month: "YYYY-MM" | null, payoff_month_index: u32 | null, total_interest: MoneyDto, total_paid: MoneyDto, remaining_balance: MoneyDto, has_negative_amortization: bool }], projections: [{ month_index: u32, year_month: "YYYY-MM", loans: [{ loan_id: UUID, starting_balance: MoneyDto, interest: MoneyDto, principal: MoneyDto, payment: MoneyDto, ending_balance: MoneyDto }], total_payment: MoneyDto, total_interest: MoneyDto, total_remaining_balance: MoneyDto }], excluded_loans: [{ loan_id: UUID, status: "paused" | "paid_off" | "deleted" }], exchange_rates: [{ quote_currency: string, rate: string, rate_date: "YYYY-MM-DD" }] }` (`exchange_rates`: one entry per foreign loan currency converted, sorted by `quote_currency`, empty for a single-currency portfolio and for plans stored before Sprint 5 B3; `1 quote_currency = rate plan_currency`), where `PlanSummary = { months: u32, total_interest: MoneyDto, payoff_month: "YYYY-MM" | null }` and `MoneyDto = { amount: string, currency: string }` in `plan_currency` (= family `home_currency`). On `422 EXCHANGE_RATE_UNAVAILABLE`, the RFC 9457 problem response includes `missing_pairs: string[]` (e.g. `["USD/MDL"]`).

*Payment rules*: checked in this order — authorization (`ViewLoans` + ledger rights on payer account, `403 INSUFFICIENT_ROLE`); loan not deleted (`410 LOAN_DELETED`) and `Active` (`409 LOAN_NOT_ACTIVE`); payer account active (`410 ACCOUNT_DELETED`); `paid_date` inside the `LN-50` window (`422 INVALID_PAYMENT_DATE`); payer account in the loan currency (`422 CURRENCY_MISMATCH`; cross-currency payments are Sprint 5); `principal_portion + interest_portion == amount` (`422 INVALID_PAYMENT_SPLIT`); `principal_portion ≤ current_balance` (`422 LOAN_OVERPAYMENT`). Idempotency follows §1 rule 3 (same contract as the ledger): replay with the same `(family_id, idempotency_key)` and payload → `200 OK`, different payload (including `purpose`) or caller → `409 IDEMPOTENCY_CONFLICT`. The ledger row (`kind = loan_payment`) is written asynchronously (ADR-0009); `POST /transactions` with `kind = loan_payment` stays `422`.

*Linked payments (`LN-26`, `LD-33` (c))*: on a linked loan the payment goes into the card: `destination_account_id` is the card, the ledger row moves the money from the payer account into the card, and the loan's stored balance is not changed (the derived balance falls when the ledger row lands). It is principal-only: `interest_portion > 0` → `422 INVALID_PAYMENT_SPLIT`; there is no overpayment check, so a `principal_portion` above the derived balance is accepted and the rest stays on the card as a credit balance (`LN-26` (b); never `LOAN_OVERPAYMENT`); the payer account cannot be the card itself → `422 PAYER_IS_LINKED_ACCOUNT`; the card must be active (`410 ACCOUNT_DELETED`). Such a payment never pays the loan off.

*Cross-currency payments (`LN-55..56`, `LD-33` (b)/(d), Sprint 5 B4)*: a payer account in another currency than the loan sends `source_amount` (for example `4875.00 MDL` for a `250.00 EUR` payment). The loan moves in its own currency only; `LoanPaymentResponse.source_amount` shows `{ amount, currency }`, or `null` for a same-currency payment; `LoanPaymentRecorded` carries it. The ledger row's `amount` is what left the payer (`4875.00 MDL`) and its `destination_amount` is the loan amount (`250.00 EUR`), so `implied_rate` works as for a cross-currency transfer. A reversal mirrors both amounts: the payer gets back `4875.00 MDL` (`LD-31`).

*Reversal rules*: only the latest non-reversed payment of the loan (`409 PAYMENT_NOT_LATEST`); already reversed → `409 PAYMENT_ALREADY_REVERSED`. Authorization is checked on the payment's own `source_account_id` (the payer account, even if soft-deleted since).

**`StoredRepaymentPlanResponse` Schema** (Sprint 5 B2): `RepaymentPlanResponse` plus `{ plan_id: UUID (v7), generated_at: ISO8601, is_stale: bool, extra_budget: MoneyDto }`.

*Stored plans and staleness (`LN-52..54`)*: plans are append-only; reads return the newest row per `(family_id, strategy)` and never another family's. `portfolio_hash` is SHA-256 over the non-derived inputs: `strategy`, `extra_budget`, `plan_currency`, and per non-deleted loan its id, currency, stored balance (unlinked loans only), rate, `DebtServiceCost` and status. So a loan added, deleted, paused or resumed, or a change to an unlinked loan's balance, rate or minimum makes the stored plan stale; a linked card's spending, an FX rate change, or a rename does not. A stale plan is returned unchanged; the client regenerates it.

*Plan rules*: `Paused`, `PaidOff`, and deleted loans are excluded; an `Active` linked loan whose card has no debt (derived balance `0`) is left out of the simulation (nothing to pay); loans in other currencies are converted at the rate from the `FX-04` lookup for the generation day (UTC; the latest official `rate_date` on or before it, see §2.9), and any missing pair → `422 EXCHANGE_RATE_UNAVAILABLE` listing the pairs, converted as `round_half_even(amount × rate, 2)` with a non-zero amount that rounds to `0.00` becoming `0.01` (`LN-45`); the simulation stops at 600 months and returns `200` with the loans still unpaid (`payoff_month: null`, `remaining_balance > 0`) instead of an error (`LN-38`, `IMP-15`).

**Debt Planner Error Codes**: `400 INVALID_JSON` *(malformed JSON, unknown field such as `linked_account_id` on `PUT`, missing `current_balance` on an unlinked `POST`, or malformed / wrong-version body UUIDs)*, `400 INVALID_QUERY_PARAM` *(malformed boolean or query parameters)*, `400 INVALID_LOAN_KIND_ID` *(non-UUID or non-v4 `{id}`)*, `400 INVALID_LOAN_ID` *(non-UUID or non-v4 `{id}`)*, `400 INVALID_LOAN_PAYMENT_ID` *(non-UUID or non-v7 `{payment_id}`)*, `400 INVALID_CURSOR` *(incl. non-v7 cursor ID)*, `400 INVALID_PAGE_LIMIT`, `403 INSUFFICIENT_ROLE`, `404 LOAN_KIND_NOT_FOUND`, `404 LOAN_NOT_FOUND`, `404 LOAN_PAYMENT_NOT_FOUND`, `404 PLAN_NOT_FOUND`, `404 ACCOUNT_NOT_FOUND`, `409 IDEMPOTENCY_CONFLICT`, `409 LOAN_NOT_ACTIVE`, `409 INVALID_STATUS_TRANSITION`, `409 CANNOT_MODIFY_SYSTEM_LOAN_KIND`, `409 PAYMENT_NOT_LATEST`, `409 PAYMENT_ALREADY_REVERSED`, `409 LOAN_ALREADY_LINKED`, `409 ACCOUNT_ALREADY_LINKED`, `409 LOAN_NOT_LINKED`, `409 LINKED_PAYMENT_NOT_REVERSIBLE`, `410 LOAN_DELETED`, `410 LOAN_KIND_DELETED`, `410 ACCOUNT_DELETED`, `422 CURRENCY_MISMATCH`, `422 NON_POSITIVE_AMOUNT` *(`principal`, initial `current_balance`, `monthly_payment`, or payment `amount <= 0`)*, `422 NEGATIVE_AMOUNT` *(`principal_portion`, `interest_portion`, or `extra_budget < 0` via `NonNegativeMoney`)*, `422 INVALID_PAYMENT_SPLIT`, `422 LOAN_OVERPAYMENT`, `422 INVALID_PAYMENT_DUE_DAY`, `422 INVALID_PAYMENT_DATE`, `422 EXCHANGE_RATE_UNAVAILABLE`, `422 INVALID_LOAN_NAME`, `422 INVALID_LENDER_NAME`, `422 INVALID_LOAN_KIND_NAME`, `422 INVALID_INTEREST_RATE`, `422 INVALID_CURRENCY_CODE`, `422 ARITHMETIC_OVERFLOW`, `422 ACCOUNT_NOT_CREDIT_CARD`, `422 LOAN_KIND_NOT_LINKABLE`, `422 LINKED_LOAN_KIND_LOCKED`, `422 LINKED_LOAN_BALANCE_DERIVED`, `422 PAYER_IS_LINKED_ACCOUNT`, `422 CROSS_CURRENCY_SOURCE_AMOUNT_REQUIRED`, `422 SAME_CURRENCY_SOURCE_AMOUNT_FORBIDDEN`.

### 2.6 Recurring Payments (Committed Obligations)
```http
GET    /recurring?linked_loan_id=...     # List active utility bills, subscriptions, rent, and loan-bound insurance
POST   /recurring                        # Register new recurring obligation with frequency config and optional linked_loan_id
GET    /recurring/{id}                   # Get recurring obligation details
PUT    /recurring/{id}                   # Update recurring obligation
DELETE /recurring/{id}                   # Deactivate/soft-delete obligation
POST   /recurring/{id}/records           # Record actual payment made for a period
```

### 2.7 Monthly Budget & Envelopes
```http
GET    /budget/{year}/{month}            # Get monthly budget with status (Draft/Active), envelopes, and spent amounts
PUT    /budget/{year}/{month}/envelopes  # Draft status only: adjust discretionary envelope spending limits
POST   /budget/{year}/{month}/approve    # Owner only: approve draft budget -> transitions to Active, locks envelope limits (ADR-0013)
```

### 2.8 Savings Goals (Future Planning)
```http
GET    /goals                            # List savings goals, calculated current_saved, and on-track status
POST   /goals                            # Create new savings goal with target date, target amount, and monthly target
GET    /goals/{id}                       # Get goal details and contribution history
PUT    /goals/{id}                       # Update goal details
DELETE /goals/{id}                       # Soft-delete goal
POST   /goals/{id}/contributions         # Record a deposit/contribution toward the savings goal
```

### 2.9 Currency & Exchange Rates
```http
GET    /exchange-rates?base_currency=MDL&quote_currency=EUR&date=2026-12-10   # Official rate for one pair on a date (ADR-0015, ADR-0016 amendment)
```

Served by `ledger_service` (Sprint 5 B3, `FX-07`). **Auth**: `ViewFamilyWorkspace` (every member: `Owner`, `Member`, `Child`, any `Guest`). **Query** (unknown parameters rejected): `base_currency`, `quote_currency` (ISO 4217, required), `date` (`YYYY-MM-DD`, optional; default today UTC). **Response** `200 OK` `ExchangeRateResponse { base_currency, quote_currency, rate: string (8 dp), rate_date: "YYYY-MM-DD", provider: "bnm" | "ecb", is_derived: bool }`, meaning `1 quote_currency = rate base_currency`. The rate is the `FX-04` lookup: the stored row with the latest `rate_date <= date` (`bnm` before `ecb` on the same date), else the inverse pair (`1 / rate`), else a cross rate through MDL from `bnm` rows dated by the older leg; inverse and cross rates are rounded half-even to 8 dp and have `is_derived: true`. **Errors**: `400 INVALID_QUERY_PARAM` (missing or malformed parameter), `422 EXCHANGE_RATE_UNAVAILABLE` with `missing_pairs: ["{quote}/{base}"]`, plus the shared family-route `400 MISSING_FAMILY_ID` / `401` / `403`.

Rates are written only by the daily `exchange_rate_fetcher` (BNM CSV for MDL rates, ECB via Frankfurter for EUR rates), insert-only per `(provider, base_currency, quote_currency, rate_date)`; there is no write API.

### 2.10 Analytics & Surplus Calculation
```http
GET    /analytics/monthly-surplus?months=3 # Computes true disposable surplus over trailing months in home display currency
GET    /analytics/by-account?from=...&to=... # Balance history & cash flows
GET    /analytics/by-category?month=...      # Spending breakdowns by category
```
