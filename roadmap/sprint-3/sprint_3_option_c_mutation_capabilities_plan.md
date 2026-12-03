# FamilyLedger — Sprint 3: Server-Computed Transaction Capabilities (Option C)

> **Status:** `Approved` by the human owner (2026-12-02) and implemented together with B1 (2026-12-03). See §7 for decisions and delivery status.
> **Scope:** `backend/` (`domain`, `infrastructure`, `lambdas/ledger_service`), `documentation/architecture/api-design.md`, `backend/specs/domain/ledger-immutability.md`, and the matching `frontend-web/` clean-up.
> **Source:** Sprint 3 UI code review (2026-12-02), findings 5 and 6. Option A (client-side ownership check with `GET /accounts?include_deleted=true`) is already shipped in `frontend-web` commit `57d20de`; this plan is the follow-up the user chose ("A now, C later").
> **Dependency:** fix plan `sprint_3_phase1_review_fix_plan.md` §B1 (`LD-21` own-account check) was implemented in the same change, before C2.

---

## 1. Problem

The ledger feed decides on the client whether to show **Amend** / **Delete** on each row, using information it only partly has:

| Decision | What the client uses today | Gap |
| :--- | :--- | :--- |
| Row already amended (`LD-15`/`LD-16` reject it) | `collectSupersededTransactionIds` over the rows **currently loaded** (`frontend-web/src/app/features/ledger/utils/ledger-policy.ts`) | Misses amendments on later pages or excluded by the active filters, so the button shows and the server answers `409 TRANSACTION_ALREADY_AMENDED` (now handled as a stale refresh, but still a wasted round trip and a confusing flash). |
| Caller may mutate (`LD-17`, `LD-21`) | `recorded_by == me` plus account owners from `GET /accounts?include_deleted=true` | Duplicates the domain rule in TypeScript, depends on which accounts the caller can **see** (`PaymentAccount::can_view`), and must be kept in sync by hand with `authorize_transaction_mutation`. |

**Goal:** `GET /transactions` returns, per row and for the calling member, `is_amended`, `can_amend` and `can_delete`, computed by the **same domain code** that guards `POST /transactions/{id}/amend` and `DELETE /transactions/{id}`. The frontend stops inferring them.

**Non-goals:** changing who may amend/delete (that is `LD-17`/`LD-21`); changing `include_audit` semantics; adding capabilities to `POST` responses (see Q1).

---

## 2. Design

### 2.1 Domain (`backend/domain`)

Add one pure function next to `guard_mutable_target` in `domain/src/entities/transaction.rs`:

```rust
/// What the caller may do with this row right now. Mirrors the guards of `amend_at` and
/// `soft_delete_at` exactly, so the UI never offers an action the server would refuse.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TransactionCapabilities {
    pub can_amend: bool,
    pub can_delete: bool,
}

impl Transaction {
    pub fn capabilities_for(
        &self,
        is_already_amended: bool,
        touched_accounts: &[&AccountAccess],   // the original's source/destination, deleted ones included
        caller_member_id: MemberId,
        caller_role: Role,
        caller_permissions: &[Permission],
    ) -> TransactionCapabilities { … }
}
```

- Implementation calls the existing `guard_mutable_target(...)` (after B1 it already takes `target_accounts`). `Ok(())` → `can_delete = true`.
- `can_amend = can_delete && <amend-only preconditions>` — today only the open question Q2 (`LoanPayment`).
- **No new rule logic.** The function is a read-only projection of the guards; Property rule `LD-26` pins this (§3).
- `can_amend` covers only the **original row**. Whether a specific corrected payload is acceptable (own/active accounts, category kind, currency) is still decided on submit (`validate_corrected_payload`). Documented in the doc comment.

### 2.2 Port & repository (`domain/src/ports.rs`, `infrastructure`)

Change `TransactionRepository::list_keyset` to return a listing projection instead of bare aggregates:

```rust
/// One row of a ledger listing with the facts needed to compute caller capabilities.
pub struct ListedTransaction {
    pub transaction: Transaction,
    pub is_amended: bool,
    pub touched_accounts: Vec<AccountAccess>,   // 0..=2, deleted accounts included
}
```

SQL changes in `build_list_keyset_query` (`infrastructure/src/repositories/transaction_repository.rs`):

```sql
SELECT t.…,
       EXISTS (SELECT 1 FROM ledger_transactions am
               WHERE am.family_id = t.family_id
                 AND am.amendment_of_id = t.id
                 AND am.deleted_at IS NULL)              AS is_amended,
       sa.owner_member_id AS src_owner, sa.kind AS src_kind, sa.currency AS src_currency, sa.deleted_at AS src_deleted_at,
       da.owner_member_id AS dst_owner, da.kind AS dst_kind, da.currency AS dst_currency, da.deleted_at AS dst_deleted_at
FROM ledger_transactions t
LEFT JOIN payment_accounts sa ON sa.family_id = t.family_id AND sa.id = t.source_account_id
LEFT JOIN payment_accounts da ON da.family_id = t.family_id AND da.id = t.destination_account_id
WHERE t.family_id = $1 …
```

- `is_amended` uses exactly the predicate of `EXISTS_ACTIVE_AMENDMENT_SQL` (the one `amend`/`soft_delete` use), served by the existing `idx_tx_amendment_of (family_id, amendment_of_id)`.
- The joins hit `payment_accounts` by primary key. **No `deleted_at` filter** on the joins, matching `lock_account` — deleted own accounts still count as owned (`LD-21`).
- Ledger already reads `payment_accounts` (member-scope `EXISTS`, `lock_account`), so no new cross-context coupling.
- **No migration.** No new index needed. Read path stays `BEGIN READ ONLY`, keyset, parameterized.
- Only callers of `list_keyset`: the list handler and `infrastructure/tests/ledger_repository_pg.rs` (mechanical update to `.transaction`).

### 2.3 Handler & wire contract (`lambdas/ledger_service`)

- `list_transactions_workflow` maps each `ListedTransaction` with `tx.capabilities_for(is_amended, &accounts, claims.member_id, claims.role, &claims.permissions)`. Caller identity comes only from the verified `AuthClaims` (ADR-0011/0021).
- New list item DTO (recommended, see Q1):

```rust
#[derive(Serialize)]
pub struct TransactionListItem {
    #[serde(flatten)]
    pub transaction: TransactionResponse,
    pub is_amended: bool,
    pub can_amend: bool,
    pub can_delete: bool,
}
```

- `enrich_transactions` (FX spread) keeps working on `&[Transaction]`; the workflow zips its output with the capabilities.
- `api-design.md` `GET /transactions` row: document the three fields, that they are **caller-specific**, and that they are advisory (the mutation endpoints still enforce the rules; races still return `409`/`410`).

### 2.4 Frontend (`frontend-web`)

- `ledger-dto.ts`: `TransactionListItem extends TransactionResponse { is_amended; can_amend; can_delete }`; `LedgerApi.listTransactions` returns it.
- `transactions-feed`: `canMutate(tx)` → `tx.can_amend` / `tx.can_delete` (separate buttons); `isSuperseded(tx)` → `tx.is_amended`.
- Delete from `ledger-policy.ts`: `canMutateTransaction`, `collectSupersededTransactionIds` (+ their specs). Remove `accountOwnerById`.
- **Keep:** `GET /accounts?include_deleted=true` (still needed for account labels), the `TRANSACTION_ALREADY_AMENDED` / `TRANSACTION_DELETED` stale handling (still needed for races between two devices).
- `canRecord` / form account filtering are unchanged (recording rules are not part of this plan).

---

## 3. Spec changes (`backend/specs/domain/ledger-immutability.md`) — drafts for approval

Rules are added as `Draft`; only a human may set `Approved`. Proposed text:

| ID | Status | Origin | Given | Action | Expected |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `LD-25` | `Draft` | `human` | (a) `Reversal` row; (b) soft-deleted row; (c) row with `is_already_amended == true`; (d) active un-amended `Expense` recorded by `M1` on account owned by `M1`, caller `M1` with `RecordOwnTransactions` only; (e) same as (d) but the account is soft-deleted; (f) same as (d) but account owned by `M2`; (g) row recorded by `M2`, caller `M1` with `RecordOwnTransactions` only; (h) any active un-amended non-`Reversal` row, caller with `RecordAnyTransaction` or `Role::Owner`; (i) caller `Guest([ViewAllTransactions])` | `tx.capabilities_for(is_already_amended, touched_accounts, caller…)` | (a)(b)(c)(f)(g)(i) → `can_amend == false && can_delete == false`; (d)(e)(h) → `can_amend == true && can_delete == true` (subject to Q2 for `LoanPayment`) |
| `LD-26` | `Draft` | `human` | Any `Transaction`, `is_already_amended`, touched `AccountAccess` list and caller | `capabilities_for(...)` vs. `soft_delete_at(...)` on a clone with the same inputs | `can_delete == soft_delete_at(...).is_ok()`; and `can_amend == true` implies the original-row guard of `amend_at` does not return `CannotAmendReversal`, `TransactionDeleted`, `TransactionAlreadyAmended` or `InsufficientRole` (Property, format `P`) |

API-level behaviour (Layer 2b) is covered by handler tests in `lambdas/ledger_service/tests/ledger_api.rs`. `backend/specs/api/` has no ledger spec today — see Q4.

---

## 4. Vertical slices

Each slice is end-to-end (repository → handler → wire → frontend) and testable on its own.

| Slice | Delivers | Blocked by | Est. |
| :--- | :--- | :--- | :--- |
| **C0** | `LD-25`/`LD-26` drafted in the spec, Q1–Q4 answered, `api-design.md` row updated. Human approves rules. | — | 0.25 d |
| **C1** | **`is_amended` end-to-end.** `ListedTransaction { transaction, is_amended }` (accounts field added in C2), `EXISTS` column, `TransactionListItem` with `is_amended`, frontend `isSuperseded` uses it and `collectSupersededTransactionIds` is deleted. **Fixes review finding 6 at the source.** | C0 (contract only) | 0.5 d |
| **C2** | **`can_amend` / `can_delete` end-to-end.** `Transaction::capabilities_for` + blind tests `LD-25`/`LD-26`; account joins in `list_keyset`; handler computes per caller; frontend uses the flags and deletes `canMutateTransaction`/`accountOwnerById`. | **B1** (`LD-21` implemented: `guard_mutable_target` takes `target_accounts`), C1 | 1 d |

C1 can ship before B1. C2 must not ship before B1, otherwise the server would advertise `can_delete == true` on rows touching another member's account that B1 will later refuse — or, if built on the pre-B1 guard, it would contradict the already-approved `LD-21`.

### Tests per slice

- **C1** — infra (`ledger_repository_pg.rs`, Testcontainers): original + amendment → original `is_amended == true` with `include_audit = true`; amendment pair present but `Corrected`… (see Q3) ; plain row `false`; cross-family rows never match. SQL-builder unit test: query still has no `OFFSET`, all values bound. Handler test: JSON has `is_amended`. Frontend: superseded badge/actions from the flag on a row whose amendment is **not** in the loaded page.
- **C2** — domain blind tests `ld_25_*`, `ld_26_*` in `domain/tests/ld_ledger_immutability.rs`; `cargo test -p domain --test spec_traceability`. Infra: `touched_accounts` returned for deleted accounts and both legs. Handler: Child own row (`true/true`), Child own row on deleted own account (`true/true`), Child row on parent's account (`false/false`), Owner any row (`true/true`), Guest view-all (`false/false`), `Reversal` (`false/false`). Frontend: buttons follow flags; spec for `canMutateTransaction` removed with the function.

### Verification gates

`backend/`: `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace` (incl. `spec_traceability`, Docker PG integration tests).
`frontend-web/`: `pnpm lint`, `pnpm test`, `pnpm build`.

---

## 5. Door classification

- **One-way doors:** none. No migration, no EventBridge schema change, no RBAC rule change.
- **Public API change:** additive fields on `GET /transactions` items only — non-breaking for existing clients. Becomes a contract the frontend relies on once C2 removes the client logic (treat field removal later as breaking).
- **Two-way doors:** domain projection function, repository projection type, frontend clean-up, tests, docs.

---

## 6. Open questions (answer in C0)

- **Q1 — Where do the fields live?** (a) **Recommended:** list-only `TransactionListItem` (flattened), so `POST /transactions` and `/amend` responses are unchanged; the frontend refreshes the feed after every mutation anyway. (b) Add to `TransactionResponse` everywhere — simpler type, but every write path and idempotent replay must then compute caller-specific flags.
- **Q2 — `LoanPayment` rows.** The domain guard does not block amending/deleting an original `LoanPayment` (only the *corrected* kind may not be `LoanPayment`), but the frontend hides both actions. Should `LD-25` set `can_amend`/`can_delete` to `false` for `LoanPayment` (and should `guard_mutable_target` then reject it too, keeping `LD-26` true)? Needs a decision with the loans bounded context (schedule/principal consistency).
- **Q3 — Corrected entry deleted.** If the `Corrected` row of an amendment is soft-deleted while its `Reversal` stays, the original is still "amended" (the active `Reversal` matches `EXISTS_ACTIVE_AMENDMENT_SQL`). Confirm that is intended, because it means the original can never be re-amended and the money effect is "reversed, nothing recorded".
- **Q4 — Spec home for API behaviour.** Keep API checks as untagged handler tests, or register a ledger API spec prefix (e.g. `LA`) under `backend/specs/api/` for `GET /transactions` capability flags?

---

## 7. Decisions & delivery (2026-12-03)

**Answers:** Q1 → (a) list-only `TransactionListItem`. Q2 → block `LoanPayment` in both the flags and `guard_mutable_target`, as new rule `LD-27` (`422 CANNOT_MUTATE_LOAN_PAYMENT`). Q3 → keep the semantics; documented in the spec vocabulary (`is_already_amended`). Q4 → untagged handler tests. `LD-25`, `LD-26`, `LD-27` were added as `Approved` (origin `human`).

**Design deviations from §2:**
- The port carries `ListedTransaction { transaction, state: MutationTargetState { is_already_amended, touched_accounts } }`; amend/soft-delete callbacks receive the same `&MutationTargetState`, so list and mutation paths share one shape.
- `capabilities_for` takes `&[AccountAccess]` (not `&[&AccountAccess]`). `can_amend == can_delete` today, because the only amend-only precondition (Q2) became a shared guard.
- The list handler still truncates the `limit + 1` sentinel row before FX enrichment.

**Delivered:**

| Area | Item | Status |
| :--- | :--- | :--- |
| Domain | B1 `LD-21` own-account check (fail-closed, deleted own accounts count), `LD-27` guard, `capabilities_for` | Done |
| Domain tests | Existing LD-13…17 tests pass the original's real accounts; blind tests `ld_21_*`, `ld_25_*`, `ld_26_*`, `ld_27_*` | See PR summary |
| Infrastructure | `list_keyset` projects `is_amended` + both legs' accounts (no `deleted_at` filter); amend/soft-delete load the original's accounts under lock | Done; PG tests added, need Docker to run |
| Handler | `TransactionListItem`; capabilities from verified `AuthClaims`; `CANNOT_MUTATE_LOAN_PAYMENT` → 422 | Done; handler tests added |
| Docs | `api-design.md`, `ubiquitous-language.md`, spec vocabulary | Done |
| Frontend | Flags drive Amend/Delete separately and the superseded badge; `canMutateTransaction`, `collectSupersededTransactionIds`, `accountOwnerById` removed; `errors.CANNOT_MUTATE_LOAN_PAYMENT` (EN/RU) | Done |
