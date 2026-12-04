# FamilyLedger — Sprint 3 Phase 1 Review: Remediation Plan

> **Status:** `Ready for implementation` (D1–D7 approved 2026-12-02; ADR-0006/0012/0015 revisions `Accepted`; specs `AC-15..21` and `LD-19..24` `Approved`, `AC-13`/`AC-14` `Deprecated`; Step 0 choices finalized). **Implemented 2026-12-04** on `feat/sprint-3`. Offline gates are green. Workstation gates (PG16 suite, `sam validate`, ARM64 builds, dev deploy, T16) are still open; see §13.
> **Scope:** `backend/` on branch `feat/sprint-3` (Phase 1: Slices B0–B5), plus the documentation and spec changes the fixes need.
> **Source:** Phase 1 backend code review dated 2026-12-01, with 9 findings (`R1`–`R9`).
> **Chosen direction (revised 2026-12-02):** **Watermarked snapshots, maintained asynchronously.**
> The ledger accepts writes on their real business date in any month. Snapshots work as a *cache*: each one is stamped with an `as_of` watermark, and the balance read adds back whatever the snapshot hasn't absorbed yet. A separate worker rebuilds affected snapshots from the full ledger, triggered by events and backed by a nightly sweep. The balance is exact whether or not the worker has run.
> This replaces the earlier *closed-period* direction (Option 1: `409 PERIOD_CLOSED`, Void on delete, `closed_through` in the UI). §2.6 explains why.

---

## 1. Summary of findings

| ID | Severity | Finding | Location |
|----|----------|---------|----------|
| `R1` | Important | Amending a transaction from a month that already has a snapshot never changes `current_balance`. Both new rows are dated before the snapshot cutoff, so the balance formula skips them. | `domain/src/entities/transaction.rs:368` (`amend_at`); `accounts_service/src/handlers/accounts.rs:334-353` |
| `R2` | Important | Deleting a transaction, or recording a backdated one, inside a month that has a snapshot never changes `current_balance`. | `ledger_service` record/delete paths; same balance derivation |
| `R3` | Important | A caller with only `RecordOwnTransactions` can amend or delete a transaction that moves money in accounts they don't own. | `domain/src/entities/transaction.rs:675` (`authorize_transaction_mutation`) |
| `R4` | Important | The snapshot service computes snapshots for months that haven't ended. Recomputing an earlier month silently leaves later snapshots stale. | `accounts_service/src/snapshot_service.rs:82-110` |
| `R5` | Important | The `TransactionDeleted` and `TransactionReversed` events carry too little data for downstream consumers (snapshot worker, budget/loan projections). The Reversal row has `category_id: None`. | `domain/src/events/mod.rs:92-111`; `transaction.rs:966` (`build_reversal_transaction`) |
| `R6` | Nit | A snapshot upsert on conflict returns and publishes a newly generated id. The database keeps the old id. | `infrastructure/src/repositories/account_snapshot_repository.rs:49` |
| `R7` | Nit | An idempotent replay returns the stored transaction before checking who is asking. | `transaction_repository.rs:452` (`run_record`), `:639` (`try_replay_amendment`) |
| `R8` | Nit | Wildcard `_ =>` arms in the error mapping silently turn any new `DomainError` into 422. | `api/src/errors.rs:129` and `validation_error_code` |
| `R9` | Nit | ADR-0015 and the glossary say there is "one rate per pair". The schema and code keep rate history. | `decisions/0015-…md:51`, `domain/ubiquitous-language.md:37` |

`R1`, `R2` and `R4` share one root cause. The balance formula assumes nothing ever lands in a month after that month's snapshot exists, but the write paths allow it. Workstream A fixes the root cause by changing the **read** formula so it no longer depends on that assumption. The other workstreams are independent of it.

One more issue was found while preparing this plan:

| ID | Severity | Finding | Location |
|----|----------|---------|----------|
| `R10` | Important | `derive_balance_for_account` reads the latest snapshot and the movements in **two separate** read-only transactions. If a snapshot is written between the two reads, the balance can double-count or miss rows. This becomes much more likely once snapshots are rebuilt asynchronously. | `accounts_service/src/handlers/accounts.rs:343-353`; `account_snapshot_repository.rs:116-142` |

---

## 2. Core rule: watermarked snapshots

### 2.1 Definitions

- **`EOM(M)`** is `YearMonth::end_of_month_utc()` for month `M`. All month bucketing uses this one function in Rust; SQL never formats `year_month`.
- A ledger row **touches** an account if the account is its `source_account_id` or its `destination_account_id`. Its **leg** for that account is the signed amount in that account's native currency (cross-currency rows use `destination_amount` on the destination leg). Only the existing movement reader (`build_movements_query` → `reconstitute_movement`) computes legs.
- **`as_of`** is a new column on `account_balance_snapshots`, a timestamp watermark.
- A row is **visible at watermark `w`** if `created_at <= w AND (deleted_at IS NULL OR deleted_at > w)`.
- A row is **active now** if `deleted_at IS NULL`.

### 2.2 The invariant

> **SNAP-W (Watermarked Snapshot):** For every snapshot `S` of account `A` and month `M`:
> `S.closing_balance == A.opening_balance + Σ legs(A) of rows with occurred_at <= EOM(M) that are visible at S.as_of`.

A snapshot is never wrong. It can only be *behind*: it reflects the ledger as it stood at `as_of`.

### 2.3 Balance read formula (replaces the ADR-0006 formula)

With `S` = the latest snapshot of the account and `C = EOM(S.year_month)`:

```
current_balance = S.closing_balance
  + Σ legs of active rows WHERE occurred_at >  C                              -- (a) normal path, as today
  + Σ legs of active rows WHERE occurred_at <= C AND created_at >  S.as_of    -- (b) backdated, not yet folded in
  − Σ legs of rows        WHERE occurred_at <= C AND created_at <= S.as_of
                                  AND deleted_at > S.as_of                    -- (c) folded in, deleted since
```

- With no snapshot, the formula stays `opening_balance + Σ active rows`.
- (b) and (c) only cover rows written or deleted after `as_of`, so they stay small. An index on `(account_id, created_at)` serves (b), and one on `(account_id, deleted_at)` serves (c).
- Amends need no special case. Reversal and Corrected are ordinary new rows: in (a) or (b) depending on their dates.
- **`R10`:** the snapshot lookup and all three sums run in **one** read-only transaction, so they see one consistent DSQL snapshot.

**Proof sketch.** Substitute SNAP-W for `S.closing_balance`. Rows in `opening + Σ legs` split into three groups:

- Rows with `occurred_at <= C` that are visible at `as_of` and still active: counted once, inside `S`.
- Rows visible at `as_of` but deleted since: inside `S`, cancelled by (c).
- Rows with `occurred_at <= C` created after `as_of`: added by (b).

Rows with `occurred_at > C` come from (a). So the result is `opening + Σ active rows`, exactly.

### 2.4 How the watermark is chosen (closes the month-end race without locks)

The snapshot writer sets

```
as_of = db_now() − WATERMARK_LAG        -- WATERMARK_LAG = 6 minutes (D2)
```

and reads rows with `created_at <= as_of`. The 6 minutes cover Aurora DSQL's 5-minute maximum transaction duration plus clock-skew margin.

Why this is safe:

- Any row with `created_at <= as_of` has either committed before the writer's read started, so the writer sees it, or it failed. Nothing is in flight.
- Any write still in flight has `created_at > as_of`, so formula (b) counts it.
- The same holds for `deleted_at`.

This needs two things:

- **W1.** `created_at` and `deleted_at` are taken inside the OCC attempt that commits the row, from the same clock as `db_now()`. The current code does take `now` inside each attempt (`Transaction::amend` → `amend_at(…, Utc::now())`, `soft_delete` → `soft_delete_at(…, Utc::now())`). The clock source is the Lambda clock, not the database, so the lag also covers Lambda/DSQL clock skew. Task A1 verifies this for all four write paths and adds a regression test.
- **W2.** `created_at` and `deleted_at` are never changed after commit. `deleted_at` is set at most once (A4).

So the snapshot writer takes **no** lock against ledger writes, and ledger writes take **no** lock against the writer. This is the zero-contention goal of ADR-0006.

### 2.5 Behaviour per operation

| Operation | Behaviour | Snapshot effect |
|---|---|---|
| `POST /transactions` | Recorded with the client's business date in any month. No period checks. | None in the write transaction. Emits `TransactionRecorded`. If the date is on or before the latest snapshot month, the worker rebuilds from that month. |
| `POST /transactions/{id}/amend` | Reversal keeps `original.occurred_at`, so `original + Reversal == 0` in the original month. Corrected uses the client's `occurred_at`. | Emits `TransactionReversed` (and `TransactionRecorded` for the Corrected entry, if that's the current behaviour). The worker rebuilds from `min(original month, corrected month)`. |
| `DELETE /transactions/{id}` | Plain soft-delete (`deleted_at = now`), as ADR-0012 already says. Idempotent: an already-deleted row returns `410` and writes nothing. | Emits `TransactionDeleted`. The worker rebuilds from the original's month. |

`current_balance` is correct right after each of these commits, whether or not the worker has run (§2.3).

### 2.6 Why not the alternatives

| Option | Why it was rejected |
|---|---|
| **1. Closed period** (`409 PERIOD_CLOSED`, Void, `closed_through`) | Poor UX for a household app: you can't record a forgotten receipt on its real date, and fixing an October typo shifts both the October and November charts. It also needs Void semantics, a three-state amendment flag and Slice U5 rework. About 6.5 days. |
| **2. Update only the last snapshot** | Inconsistent. Older snapshots fall out of sync with newer ones, and the next incremental recompute (`prior + movements`) silently undoes the fix. It only works together with Option 1 for older months. |
| **3. Synchronous delta-cascade** (`UPDATE … WHERE year_month >= tx_month` inside the write) | Correct, but it makes the ledger write path responsible for snapshots. It needs exactly-once gating of the delta on retries and replays, and per-leg delta logic duplicated outside the movement reader. Its month-end race against the snapshot job needs `FOR UPDATE`/`FOR KEY SHARE` conflict behaviour that hasn't been verified on DSQL. |
| **4. Async worker on the old formula** | `current_balance` stays wrong until the worker runs, and stays wrong for good if an event is lost (`publish_best_effort`). |

---

## 3. Decisions requiring human approval

| ID | Decision | Recommendation | Alternatives |
|----|----------|----------------|--------------|
| `D1` | Model for backdated writes | **Watermarked snapshots + async rebuild (§2).** Backdated record, amend and delete are allowed in any month. | Option 1 or 3 from §2.6. |
| `D2` | `WATERMARK_LAG` | **6 minutes** (DSQL 5-minute transaction limit + 1 minute skew margin), as a config constant. | Smaller lag with DB-side timestamps (`now()` in SQL). Rejected for now because it changes all insert paths. |
| `D3` | Reversal `occurred_at` on amend | **`original.occurred_at`**, so the pair cancels in the original month and monthly charts stay correct. `created_at` records when the amend happened. | `now`. Rejected: it moves the effect into the current month and distorts both months' charts. |
| `D4` | How snapshots are rebuilt | **From the full ledger, never by applying deltas:** `closing(M) = opening + Σ legs(rows ≤ EOM(M), visible at as_of)` for every month from the earliest affected month to the latest snapshot, all with one shared `as_of`. Idempotent, independent of event order, safe to run twice. | Incremental `prior + movements(M)`. Allowed as an optimization only if `prior` has the same `as_of`; not in this sprint. |
| `D5` | How the worker is triggered | **Three layers:** (1) **events.** A `snapshot_worker` Lambda consumes `TransactionRecorded`, `TransactionReversed` and `TransactionDeleted` from EventBridge through a **Standard SQS queue + DLQ** (5s batch window, `ReportBatchItemFailures`; EventBridge rules only support static FIFO `MessageGroupId`s and ledger events touch 1–4 accounts, while full-ledger OCC rebuilds are idempotent and order-independent). (2) **a nightly sweep** rebuilds any account whose latest snapshot has rows matched by formula (b) or (c), catching lost events. (3) **month-end close.** The existing scheduled computation creates the new month's snapshot after `EOM(M) + WATERMARK_LAG`. | Nightly sweep only. Simpler, but historical charts lag up to a day. |
| `D6` | Rebuilding when later snapshots exist | **Always rebuild forward** from the requested month through the latest existing snapshot, in one transaction. Event/sweep rebuilds clamp start month to `max(from_month, earliest_existing_snapshot_month)` so backdating before an account's first snapshot never creates rows for months that have no snapshot. | Refuse with `409 SNAPSHOT_SUPERSEDED` (old plan). Not needed: rebuilds can't make anything inconsistent. |
| `D7` | Never snapshot a month that hasn't ended (`R4`) | **Reject a target month unless `EOM(M) + WATERMARK_LAG < now`** (`MonthNotClosed`, `422 MONTH_NOT_CLOSED` on the API path, and a skip with a log line in the worker). | — |

---

## 4. Workstream A — Watermarked snapshots (`R1`, `R2`, `R4`, `R6`, `R10`)

### A1. Schema and timestamp discipline

- Update `20260616000005_create_account_balance_snapshots.sql` directly to include `as_of TIMESTAMPTZ NOT NULL` and recreate the dev schema cleanly (safe because the application is not currently running, and avoids Aurora DSQL's lack of `ALTER COLUMN ... SET NOT NULL`).
- New indexes on `ledger_transactions`, following the conventions in `architecture/aurora-dsql.md` (async index creation, and update the embedded migration count assertion in `infrastructure/src/db/migrations.rs`):
  - `(family_id, source_account_id, created_at)` and `(family_id, destination_account_id, created_at)`, for formula (b) and the sweep;
  - `(family_id, source_account_id, deleted_at)` and `(family_id, destination_account_id, deleted_at)`, for formula (c), unless the planner already serves (c) well enough. Measure with `EXPLAIN` on PG16.
- **W1 verification:** confirm that every write path (`record_*`, `amend`, `soft_delete`) takes `now` inside the closure that `retry_on_occ` re-runs. Add a domain-level test that `created_at`/`deleted_at` come from the timestamp passed to `*_at(…, now)`. Document W1/W2 in ADR-0006.

### A2. Domain

- `domain/src/entities/account_balance_snapshot.rs`: add `as_of: DateTime<Utc>` to `AccountBalanceSnapshot`; add `snapshot_id: SnapshotId` (`R6`) and `as_of: DateTime<Utc>` to `AccountBalanceSnapshotted`.
- Replace `compute_month_end_snapshot(account, prior, month, movements, now)` with a full-ledger version, `compute_snapshots_forward(account, from_month, through_month, movements_visible_at_as_of, as_of, now) -> Vec<AccountBalanceSnapshot>`. It produces one snapshot per month in the range from a running sum over `opening_balance` + legs. It's a pure function, so it can be tested on its own.
- `derive_current_balance(account, latest, movements: &[LedgerMovement])` where `LedgerMovement` gains `created_at: DateTime<Utc>` and `deleted_at: Option<DateTime<Utc>>` (matching `AC-15`–`AC-17`; pure domain classifies `(a)/(b)/(c)` while SQL only fetches rows matching `(a)`, `(b)`, or `(c)`). This pure function applies §2.3.
- `YearMonth`: add `fn from_utc(DateTime<Utc>) -> YearMonth` if it's missing. It is the only bucketing function.
- `domain/src/errors.rs`: add `DomainError::MonthNotClosed { year_month }`.
- `amend_at` (`transaction.rs:368-377`): **change** the Reversal's date. Today the code passes the client's corrected `occurred_at` to `build_reversal_transaction`; it must pass `original.occurred_at` (`D3`, `LD-19`). The Corrected entry keeps the client's date. Update the doc comments to state the dating rule.
- `build_reversal_transaction`: copy `original.category_id` onto the Reversal (`R5`). Exempt `Reversal` from the category-kind check.

### A3. Ports and infrastructure for reads (`R10`)

- Replace the two-call read in `derive_balance_for_account` with one port method, `AccountBalanceReader::read_balance_inputs(family_id, account_id) -> BalanceInputs`. It runs **one** `BEGIN READ ONLY` transaction that:
  1. reads the latest snapshot (`year_month`, `closing_balance`, `as_of`);
  2. reads movements for (a), (b) and (c) through the shared `build_movements_query` row mapping, with three predicates or one query plus a `CASE` bucket.
- `list_active_movements_after` stays for the snapshot writer, which also needs a variant filtered by `as_of` visibility: `list_movements_visible_at(family_id, account_id, through_inclusive, as_of)`.

### A4. Soft delete is single-shot

- `update_transaction_deleted_at` (`transaction_repository.rs:762`): add `AND deleted_at IS NULL` to the `WHERE` clause and check `rows_affected == 1`. The domain already refuses to delete a deleted row (`guard_mutable_target`). This makes W2 hold at the database level too, so a racing double delete can't overwrite `deleted_at`.

### A5. Snapshot writer: single transaction, forward rebuild (`R4`, `D4`, `D6`, `D7`)

- New port method: `AccountSnapshotRepository::rebuild_forward(family_id, account_id, from_month, build) -> Vec<AccountBalanceSnapshot>`. Inside one `retry_on_occ` transaction it:
  1. computes `as_of = now − WATERMARK_LAG`;
  2. finds the target months: existing snapshot months `>= from_month` (clamped to `max(from_month, earliest_existing_snapshot_month)` for event/sweep rebuilds so backdating before an account's first snapshot never fabricates earlier rows), plus `from_month` itself if this is a month-end close;
  3. reads legs for rows with `occurred_at <= EOM(last target)` that are visible at `as_of` (since `D4` uses the full ledger, there's no `after_exclusive`);
  4. calls `build` (the `compute_snapshots_forward` closure);
  5. upserts every row with `RETURNING id, computed_at` (`R6`).
- Two rebuilds of the same account that overlap conflict on snapshot rows. `retry_on_occ` re-runs the loser with fresh data, which is correct because rebuilds are idempotent. Standard SQS batch coalescing (5s window) keeps overlapping rebuilds rare, and `retry_on_occ` safely serializes any race.
- Transaction-size limit: at most 120 rows per account for 10 years of history, well under the 3,000-row limit.
- `snapshot_service.rs`:
  - `compute_and_store_account_snapshot` becomes a thin wrapper over `rebuild_forward` that applies the `D7` guard.
  - Publish `AccountBalanceSnapshotted` for each upserted row, using the persisted id (`R6`).
- `R4` is fully covered: months that haven't ended are rejected (`D7`), and recomputing an earlier month now carries forward through every later month (`D6`).

### A6. `snapshot_worker` Lambda (`D5`)

- New dedicated crate `backend/lambdas/snapshot_worker` (`lambda_runtime` + `aws_lambda_events`), deployed in `services-template.yaml`.
- **Event handler** (Standard SQS batch, 5s batch window, `ReportBatchItemFailures`):
  - For each message, compute `from_month = min(year_month(original_occurred_at), year_month(corrected occurred_at))` for each touched account.
  - Collapse the batch to `(account_id → min from_month)`.
  - Call `rebuild_forward` only if `from_month <= latest snapshot month`. Otherwise it's a no-op, because formula (a) already covers that row.
  - Return partial batch failures so SQS retries only the failed messages.
- **Nightly sweep** (EventBridge Scheduler): for each family, find accounts whose latest snapshot has a non-empty (b) or (c). Rebuild each from the earliest `occurred_at` month among those rows.
- **Month-end close** (EventBridge Scheduler): run on the 1st at 00:10 UTC (after `WATERMARK_LAG`). Call `rebuild_forward(from_month = previous month)` for every active account.
- Infrastructure-as-code: the EventBridge rule, Standard SQS queue and DLQ, the two schedules, and IAM. Add them to `deployment/aws-deployment-and-teardown.md`.
- Observability: log the rebuild duration and the number of rows changed. Emit a metric for the sweep's "accounts repaired" count: a non-zero value means events are being lost.

### A7. API mapping

- `api/src/errors.rs`: map `MonthNotClosed` to `422 MONTH_NOT_CLOSED`. (This happens together with `R8`; see Workstream E.)

---

## 5. Workstream B — Mutation authorization (`R3`, `R7`)

### B1. Own-account check on amend and delete (`R3`)

- Change the signature to `authorize_transaction_mutation(target, target_accounts: &[&AccountAccess], caller…)`. A caller without `RecordAnyTransaction` must satisfy **both** conditions:
  - `target.recorded_by == caller_member_id`, **and**
  - `owner_member_id == caller_member_id` for every account the original touches.
- The Corrected entry's accounts are already checked by `authorize_account_recording` (`transaction.rs:834`). Keep that check.
- Plumbing: in `run_amend` (`:547`) and `run_soft_delete` (`:682`), load the original's accounts with `lock_accounts_in_order` (`FOR KEY SHARE`, the same id ordering as `load_and_lock_context`). Pass their `AccountAccess` through `guard_mutable_target`, `AmendTransactionParams` and `soft_delete_at`.
- Error: `403 INSUFFICIENT_ROLE`, unchanged.

### B2. Replay checks the caller (`R7`)

- Add `recorded_by` to the replay match in `Transaction::verify_idempotent_replay` (`transaction.rs:440`) and `verify_amendment_replay`. If a replay comes from a different member, return `409 IDEMPOTENCY_CONFLICT`. Don't return `403`, so the response doesn't reveal that the key exists.
- Apply this in `run_record` (`transaction_repository.rs:452`), in `try_replay_amendment` (`:639`), and in both `resolve_*_idempotent_race` paths.

---

## 6. Workstream C — Event payloads (`R5`)

The snapshot worker uses these events, so they must say **which months on which accounts** changed. Change `domain/src/events/mod.rs` as follows:

| Event | Fields to add | Notes |
|---|---|---|
| `TransactionRecorded` | `occurred_at` (business date). Check whether it's already there. | The worker rebuilds from `year_month(occurred_at)`. |
| `TransactionReversed` | `original_kind`, `original_occurred_at`, `corrected_occurred_at`, `category_id: Option<CategoryId>`, `source_account_id`, `destination_account_id` (the Reversal's accounts, covering the original's accounts; the accompanying `TransactionRecorded` event already carries the Corrected entry's accounts and `occurred_at`) | `occurred_at` is the Reversal's business date (`= original_occurred_at`, `D3`). |
| `TransactionDeleted` | `kind`, `amount`, `destination_amount`, `category_id`, `original_occurred_at` | `occurred_at` stays the deletion time. |

- Serialization: these events aren't consumed in production yet (Sprint 4/5), so make the change directly. Bump the event `detail-type` version suffix if the event envelope has one.
- Update `domain/event-storming.md` with the new payloads and the new consumer `snapshot_worker` → `AccountBalanceSnapshotted`, plus any EventBridge schema docs.

---

## 7. Workstream D — Documentation and specs

The usual rule applies: specs are approved by a human **before** tests are generated (ADR-0019).

| File | Change |
|---|---|
| `decisions/0006-account-balance-snapshot.md` | Rewrite the derivation formula to §2.3. Add the `as_of` column and SNAP-W. Replace the invariant "snapshot row is immutable after creation" with "snapshot rows are rebuilt from the full ledger. Each rebuild sets a new `as_of`". Add the month-end-close and rebuild triggers (§A6) and W1/W2. Record Options 1–4 from §2.6 as considered and rejected. |
| `decisions/0012-immutable-ledger-transactions.md` | §3: the Reversal keeps `original.occurred_at` (`D3`). Replace "applies the net adjustment after that month's snapshot without rewriting historical snapshots" with "affected snapshots are rebuilt asynchronously, and `current_balance` stays exact through the watermark formula". State the DELETE idempotency rule (A4). |
| `decisions/0015-multi-currency-live-exchange-rates.md` | `R9`: replace `UNIQUE (base_currency, quote_currency)` with `UNIQUE (base_currency, quote_currency, fetched_at)` and document "history is kept; reads use the latest `fetched_at`". |
| `architecture/aurora-dsql.md` | Add a section on the watermark pattern: why `WATERMARK_LAG` ≥ the 5-minute transaction limit makes `created_at <= as_of` commit-safe without locks. |
| `domain/ubiquitous-language.md` | Add **SnapshotWatermark (`as_of`)** and **SnapshotRebuild**. Update **AccountBalanceSnapshot** ("a cache of the ledger as of `as_of`; not a period close"), **TransactionAmendment** (dating rule) and **ExchangeRate** (`R9`: history kept). |
| `domain/event-storming.md` | New event payloads (Workstream C) and the `snapshot_worker` policy. |
| `architecture/api-design.md` | Amend/delete rows: dating rule, the own-account rule, `410` on a repeated DELETE, `422 MONTH_NOT_CLOSED`. Add the replay-caller rule to §Idempotency. Add a note that historical snapshot values (`GET /accounts/{id}/snapshots`) are eventually consistent while `current_balance` is exact. |
| `roadmap/sprint-3/sprint_3_plan.md` | Link this plan from P0-2 and Slices B4/B5. Note that Slice U5 needs no closed-period UX. |
| `deployment/aws-deployment-and-teardown.md` | `snapshot_worker` Lambda, Standard SQS queue + DLQ (5s batch window, `ReportBatchItemFailures`), EventBridge rule, two schedules, direct `as_of` DDL update note. |
| `backend/specs/domain/payment-accounts.md` | **Done (Approved / Deprecated):** `AC-15`–`AC-21` `Approved`; `AC-13`/`AC-14` `Deprecated`; `AC-12` updated with explicit `as_of` and `created_at <= as_of`. *Original intent:* **Rewrite `AC-13`:** October snapshot `closing = 800`, `as_of = 2026-11-01T00:04Z`. The October `−100` expense is amended on `2026-11-05` (Reversal `+100` dated in October, Corrected `−60` dated in October). Before the rebuild, `derive_current_balance` returns **840** through formula (b). After the rebuild, the October snapshot is `840` with a new `as_of`, and the balance is still **840**. Rewrite `AC-14` for `compute_snapshots_forward`. Add `AC-15` (month not ended → `MonthNotClosed`), `AC-16` (rebuild from October with a November snapshot present updates both and leaves earlier months untouched), `AC-17` (upsert returns the persisted id), `AC-18` (formula (c): a deleted row that was already folded in is subtracted), `AC-19` (rebuild is idempotent: two runs give identical closing balances). |
| `backend/specs/domain/ledger-immutability.md` | **Done (Approved):** `LD-19` Reversal dating + category, `LD-20` backdated record accepted, `LD-21` own-account check, `LD-22` replay caller, `LD-23` event payloads, `LD-24` `created_at`/`deleted_at` = `now` (W1). The single-shot DELETE at the DB level (former `LD-21` idea) is an infrastructure test (T5), because `LD-16` already covers the domain side. *Original intent:* Add `LD-19` (Reversal dated `original.occurred_at`), `LD-20` (backdated record into a snapshotted month is accepted), `LD-21` (second DELETE → `410`, `deleted_at` unchanged), `LD-22` (`RecordOwnTransactions` caller can't amend or delete a row touching another member's account), `LD-23` (replay by a different member → `409 IDEMPOTENCY_CONFLICT`). |
| `backend/specs/domain/family-rbac.md` | **Done:** Findings row 3 cross-references `LD-21`. |

---

## 8. Workstream E — Error-mapping exhaustiveness (`R8`)

- `api/src/errors.rs`: remove `_ => validation_error_code(err)` and the inner `_ => "INVARIANT_VIOLATION"`. List every `DomainError` variant explicitly, with validation variants as one `|` group that goes to `validation_error_code`, so adding a variant breaks the build until someone maps it.
- Add a unit test that iterates over a representative value of every variant and checks that none maps to `INVARIANT_VIOLATION` unless it is listed on purpose.

---

## 9. Frontend impact (`frontend-web`, Slice U5)

The closed-period UX is **no longer needed**. What remains:

- **Amend/delete:** handle `410 TRANSACTION_DELETED` (already deleted, e.g. in another tab) by refreshing the list.
- **Balance-history chart:** historical points can update a few seconds after a backdated edit. Refetch snapshots after a successful backdated write, or accept the lag. No banner.
- No `closed_through` field and no `PERIOD_CLOSED` handling.

---

## 10. Order of work

| Step | Work | Depends on | Est. |
|---|---|---|---|
| 0 | ✅ Approve `D1`–`D7`, finalize Step 0 choices (`snapshot_worker` crate, Standard SQS + DLQ, direct DDL update), accept ADR-0006/0012/0015 revisions, approve `AC-15..21`/`LD-19..24` & deprecate `AC-13`/`AC-14`, and align docs. | — | 0.5 d |
| 1 | Generate blind Layer 1 tests for `AC-15..21` and `LD-19..24`; retire `AC-13`/`AC-14` tests. | 0 | 0.5 d |
| 2 | `R8` error-mapping exhaustiveness (E). | — | 0.25 d |
| 3 | Domain: A2 (`compute_snapshots_forward`, new `derive_current_balance`, `MonthNotClosed`, Reversal category), B1/B2 domain parts, C (event payloads). | 1, 2 | 1 d |
| 4 | Infrastructure: A1 (updated `account_balance_snapshots` DDL, async indexes, migration count test, W1 check), A3 (single-transaction balance read), A4 (single-shot delete), A5 (`rebuild_forward` + `RETURNING`), B1 plumbing (original-account loading), B2 replay paths. | 3 | 1.25 d |
| 5 | Handlers: `accounts_service` balance read through A3; `snapshot_service` through A5; update `AccountSnapshotResponse` (`accounts_service/src/dto.rs`) to expose `as_of`; A7 mapping. | 4 | 0.25 d |
| 6 | `snapshot_worker` (A6): event handler, sweep, month-end close, IaC, DLQ, metrics. | 5 | 1 d |
| 7 | Tests: Layer 2a PG16 (§11), Layer 2b Lambda tests, full `cargo test` / `clippy -D warnings`. | 6 | 1 d |
| 8 | Data check on dev/staging (§12), then a code review of the fix branch. | 7 | 0.25 d |

Total ≈ **6 dev-days** (backend), with **no Slice U5 rework**. Compared with Option 1, the domain and infrastructure work shrinks (no Void, cutoff checks or DSQL lock verification), and about a day goes to the new worker Lambda instead. Use one fix branch off `feat/sprint-3`, with one commit per step.

---

## 11. Test matrix (acceptance)

| # | Scenario | Expected |
|---|---|---|
| T1 | October snapshot at 800. Amend the October −100 expense to −60, with both rows dated in October. **Worker not run.** | `201`. Reversal `occurred_at` = original's. `GET /accounts/{id}` → **840** (formula b). The October snapshot is still 800. |
| T2 | T1, then run the worker. | The October snapshot is 840 with a new `as_of`. `GET /accounts/{id}` → **840**. |
| T3 | Amend in an open month (original and corrected both in December, no December snapshot). | `201`. Net balance change = corrected − original. The worker doesn't rebuild anything. |
| T4 | `DELETE` an October transaction (+50 income) after the October snapshot. Worker not run, then run. | `204`. Balance drops by 50 right away (formula c). After the worker runs, the October snapshot has dropped by 50 and the balance is unchanged. |
| T5 | `DELETE` the same transaction again. | `410 TRANSACTION_DELETED`. `deleted_at` unchanged. No event. |
| T6 | `POST /transactions` dated `2026-08-20` with Aug, Sep and Oct snapshots present; then run the worker. | `201`. Balance is correct right away. After the worker runs, Aug, Sep and Oct each move by the amount, and July is unchanged. |
| T7 | Cross-currency transfer (USD card → EUR account) dated in October, then amended to a November date. | Each account's balance moves in its own currency right away. After the worker runs, both accounts' October snapshots exclude the transfer. |
| T8 | A Child with `RecordOwnTransactions` amends or deletes their own transaction that debits the parent's card. | `403 INSUFFICIENT_ROLE`. |
| T9 | Member B replays Member A's idempotency key with the same payload. | `409 IDEMPOTENCY_CONFLICT`. Nothing from A's transaction is in the body. |
| T10 | Compute the December snapshot on 2026-12-10, or on 2027-01-01 00:03 UTC (inside the lag). | `422 MONTH_NOT_CLOSED` / worker skip. |
| T11 | Rebuild the same account and month twice, with the same and with reordered events. | Identical `closing_balance` values. The persisted ids are unchanged (`R6`). |
| T12 | **Race:** an October write with `created_at = 2026-10-31T23:59:59Z` commits at 00:00:30. The month-end close runs at 00:10 with `as_of = 00:04`. | The row is in the snapshot (`created_at <= as_of`, committed before the read). The balance is exact. |
| T13 | **Race:** the month-end close runs while a backdated October write is in flight (`created_at > as_of`). | The row isn't in the snapshot. Formula (b) counts it. The balance is exact. The next sweep folds it in. |
| T14 | **`R10`:** a snapshot rebuild commits between the balance read's steps (simulated on PG16 with two connections). | The balance is exact, because the read runs in one transaction. |
| T15 | **Property test:** random sequences of record, amend and delete (any month), worker runs, sweeps and month-end closes, in any order, on one account. | Always `current_balance == opening_balance + Σ active legs`. After a final sweep, **every** snapshot satisfies SNAP-W. |
| T16 | An event is dropped (worker never sees it), then the nightly sweep runs. | Before the sweep, the balance is exact and the snapshot is behind. After the sweep, the snapshot satisfies SNAP-W and the "accounts repaired" metric is 1. |

T15 is the regression guard for the whole class of bug, so it belongs in `infrastructure/tests/`, running against PG16. T12/T13 use injected clocks (`*_at(…, now)` and a configurable `as_of`) rather than real sleeps.

---

## 12. Data check (dev/staging)

Because the application is not currently running and `20260616000005_create_account_balance_snapshots.sql` is recreated directly with `as_of TIMESTAMPTZ NOT NULL`, no backfill migration is needed for Sprint 3 rollout. Retain the query below (or its Rust equivalent) as an operational audit check to verify SNAP-W across any snapshot rows:

```sql
-- Snapshots whose closing_balance differs from the full-ledger value visible at as_of.
-- Sketch: the leg sign/currency rule must mirror reconstitute_movement (see note below).
WITH legs AS (
  SELECT s.id AS snapshot_id, s.account_id, s.year_month, s.closing_balance, s.as_of,
         CASE WHEN t.destination_account_id = s.account_id
              THEN COALESCE(t.destination_amount_value, t.amount_value)
              ELSE -t.amount_value END AS leg
  FROM account_balance_snapshots s
  JOIN ledger_transactions t
    ON t.family_id = s.family_id
   AND (t.source_account_id = s.account_id OR t.destination_account_id = s.account_id)
   AND t.occurred_at < (to_date(s.year_month, 'YYYY-MM') + interval '1 month')
   AND t.created_at <= s.as_of
   AND (t.deleted_at IS NULL OR t.deleted_at > s.as_of)
)
SELECT l.snapshot_id, l.account_id, l.year_month, l.closing_balance,
       a.opening_balance + SUM(l.leg) AS expected
FROM legs l JOIN payment_accounts a ON a.id = l.account_id
GROUP BY l.snapshot_id, l.account_id, l.year_month, l.closing_balance, a.opening_balance
HAVING l.closing_balance <> a.opening_balance + SUM(l.leg)
ORDER BY l.account_id, l.year_month;
```

> The `CASE` sign convention must match `reconstitute_movement` (income/expense legs, which side is `source`). Adjust it when you implement this, or better, implement the check in Rust using the movement reader and run it as a one-off. The SQL is a sketch.

Repair with `rebuild_forward(from_month = earliest failing month)` for each affected account. If production holds no Sprint 3 data yet, run this on dev/staging only and record the result in the PR.

---

## 13. Definition of done

- [x] `D1`–`D7` approved (2026-12-02).
- [x] ADR-0006/0012/0015 (as `Proposed` revisions), aurora-dsql §3.5, the glossary, event-storming, api-design, sprint_3_plan cross-links and the deployment-guide note are updated.
- [x] ADR-0006/0012/0015 revisions accepted (status → `Accepted`, 2026-12-02).
- [x] Specs `AC-15..21` and `LD-19..24` `Approved` and `AC-13`/`AC-14` `Deprecated` (2026-12-02).
- [x] Generate 1:1 blind tests for `AC-15..21` / `LD-19..24` and retire `AC-13`/`AC-14` tests (2026-12-04).
- [x] All findings `R1`–`R10` are fixed, and each has at least one test from §11 (2026-12-04; the PG16-only tests still need to run, next item).
- [x] W1/W2 are verified for every ledger write path (`LD-24`, single-shot `SOFT_DELETE_TX_SQL`) and documented in ADR-0006.
- [ ] `snapshot_worker` is deployed to dev with its DLQ and sweep metric. T16 has been exercised. *(Template, build and runbook ready: [`aws-deployment-and-teardown.md` §4.4 / §4.7](../../deployment/aws-deployment-and-teardown.md#47-snapshot-worker-operations-snapshot_worker), [`smoke-tests.md` §2B](../../deployment/smoke-tests.md). Pending: workstation deploy.)*
- [ ] `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings` and `cargo test` pass. The Layer 2a PG16 suite (including T12–T15) is green. *(First three pass offline on 2026-12-04, with 397 passed. The PG16 suite compiles but needs Docker: `cargo test -p infrastructure -- --ignored --test-threads=1`.)*
- [ ] The fix branch has been through a code review that checks for contradictions between the docs and the code.
