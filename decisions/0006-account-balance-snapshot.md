# 0006. Separate Account Balance into Snapshot Table

* **Status**: Accepted (revised 2026-12-02 — watermarked snapshots, async rebuild; originally Accepted 2026-08-26)
* **Date**: 2026-08-26 (revised 2026-12-02)
* **Deciders**: Dmitri Astafiev
* **Related**: [ADR-0012](0012-immutable-ledger-transactions.md), [ADR-0017](0017-cdc-and-event-publishing-strategies.md), [`sprint_3_phase1_review_fix_plan.md`](../roadmap/sprint-3/sprint_3_phase1_review_fix_plan.md) (findings `R1`, `R2`, `R4`, `R10`; decisions `D1`–`D7`)

## Context and Problem Statement

The current `payment_accounts` table (formerly `cards_accounts`) stores `current_balance` as a mutable column that is overwritten on every transaction. This creates a second source of truth alongside `ledger_transactions`, which is the authoritative record of all financial movements. When a transaction is recorded, both the new `ledger_transactions` row and the `current_balance` field on the account must update atomically. Under Aurora DSQL's Optimistic Concurrency Control (OCC) model, these two simultaneous row updates can produce conflicts under concurrent load. Furthermore, overwriting the balance column makes it impossible to answer historical queries such as "what was my account balance in March?", and any missed update silently causes the stored balance to diverge from the ledger.

**Revision context (2026-12-02).** The Sprint 3 Phase 1 review found that the original derivation formula (`latest_snapshot + Σ rows with occurred_at > snapshot month end`) silently ignores any ledger row written *into* a month that already has a snapshot. That covers a backdated record, an amend of an older transaction, and a soft-delete of an older transaction (`R1`, `R2`). A household app must allow these, because forgotten receipts and typo fixes are routine. This revision keeps the snapshot table and makes every balance read exact regardless of how stale the snapshots are.

## Decision Drivers

* **Single source of truth** — `ledger_transactions` must be the sole authoritative record of money movements; derived projections must not duplicate that authority.
* **Aurora DSQL OCC compatibility** — concurrent writes to multiple rows in the same transaction increase conflict probability; the balance update must be decoupled from the transaction insert.
* **Balance history** — the product requires monthly balance trend views and the ability to reconstruct any historical balance.
* **Audit trail** — financial best practices and future compliance requirements expect full reconstructibility of any account state.
* **Backdating is normal** *(added 2026-12-02)* — users record, amend and delete entries on their real business date in any past month; `current_balance` must reflect such writes immediately.

## Considered Options

1. **Keep `current_balance` on the account table** — status quo; balance updated atomically with each transaction insert.
2. **Derive balance on the fly** — remove `current_balance`; compute balance by summing `ledger_transactions` for the account on every read.
3. **Snapshot table with scheduled Lambda** — remove `current_balance` from `payment_accounts`; add a separate `account_balance_snapshots` table populated by a scheduled Lambda.

Sub-options for keeping option 3 correct under backdated writes *(added 2026-12-02)*:

* **3a. Closed periods** — reject writes dated in a snapshotted month (`409 PERIOD_CLOSED`), turn DELETE into a dated-today "void". Rejected: poor household UX (a forgotten receipt can't keep its real date; a typo fix distorts two months' charts) and significant extra surface (void semantics, `closed_through` UI).
* **3b. Update only the latest snapshot** — rejected: older snapshots fall out of sync with newer ones, and the next incremental recompute silently reverts the fix.
* **3c. Synchronous delta-cascade** — `UPDATE snapshots SET closing += Δ WHERE year_month >= tx_month` inside every ledger write. Correct, but couples the ledger write path to the snapshot projection. The delta has to be gated exactly-once across retries and replays, and per-leg delta logic gets duplicated. The month-end race needs DSQL lock-conflict behaviour that hasn't been verified.
* **3d. Async rebuild on the original formula** — rejected: `current_balance` is wrong until the worker runs, and stays wrong if an event is lost.
* **3e. Watermarked snapshots + async rebuild** — chosen (see below).

## Decision Outcome

Chosen option: **Option 3, in variant 3e — snapshot table with a watermark (`as_of`), rebuilt asynchronously, with an exact read formula.**

Option 1 is rejected because it maintains a mutable derived column that can diverge from the ledger and causes OCC conflicts. Option 2 is retained as the fallback for accounts that have no snapshot yet, but not as the sole strategy, because unbounded ledger summation degrades as transaction volume grows.

### Schema

```sql
CREATE TABLE account_balance_snapshots (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id      UUID          NOT NULL,
  family_id       UUID          NOT NULL,
  year_month      CHAR(7)       NOT NULL,  -- 'YYYY-MM'
  closing_balance NUMERIC(19,4) NOT NULL,
  currency        CHAR(3)       NOT NULL,
  as_of           TIMESTAMPTZ   NOT NULL,  -- watermark (added 2026-12-02)
  computed_at     TIMESTAMPTZ   NOT NULL DEFAULT now(),
  UNIQUE (account_id, year_month)
);
```

Supporting indexes on `ledger_transactions`: `(family_id, source_account_id, created_at)`, `(family_id, destination_account_id, created_at)`, and, if `EXPLAIN` shows they are needed, the same pair on `deleted_at`.

### Definitions

* `EOM(M)` — `YearMonth::end_of_month_utc()` of month `M`. This is the **only** month-bucketing function; SQL never formats `year_month`.
* **Leg** — the signed amount a ledger row contributes to one account, in that account's native currency (cross-currency destination legs use `destination_amount`). Legs are computed only by the shared ledger movement reader.
* A row is **visible at watermark `w`** iff `created_at <= w AND (deleted_at IS NULL OR deleted_at > w)`.

### Snapshot invariant (SNAP-W)

For every snapshot `S` of account `A` and month `M`:

```
S.closing_balance == A.opening_balance + Σ legs(A) of rows with occurred_at <= EOM(M) visible at S.as_of
```

A snapshot is never wrong, only possibly *behind*: it reflects the ledger as it stood at `as_of`.

### Balance derivation formula (used by the API layer)

With `S` = latest snapshot and `C = EOM(S.year_month)`:

```
current_balance = S.closing_balance
  + Σ legs of active rows WHERE occurred_at >  C                              -- (a) after the snapshot month
  + Σ legs of active rows WHERE occurred_at <= C AND created_at >  S.as_of    -- (b) backdated, not yet folded in
  − Σ legs of rows        WHERE occurred_at <= C AND created_at <= S.as_of
                                  AND deleted_at > S.as_of                    -- (c) folded in, deleted since
```

Accounts with no snapshot use `opening_balance + Σ legs of all active rows`. The snapshot lookup and the three sums **must** run in one read-only transaction (finding `R10`).

### Choosing the watermark

The snapshot writer sets `as_of = now − WATERMARK_LAG`, with `WATERMARK_LAG = 6 minutes` (Aurora DSQL's 5-minute maximum transaction duration plus 1 minute for clock skew). Any row with `created_at <= as_of` has therefore committed, so the writer sees it, or has failed. Any write still in flight has `created_at > as_of` and is picked up by term (b). Snapshot writes and ledger writes therefore need **no** mutual locking. This holds only if:

* **W1** — `created_at` and `deleted_at` are set inside the OCC attempt that commits the row (re-taken on every retry).
* **W2** — once committed, `created_at` never changes and `deleted_at` is set at most once (`UPDATE … WHERE deleted_at IS NULL`).

### Snapshot maintenance

* **Rebuild, never delta.** A rebuild for account `A` from month `M` recomputes every existing snapshot month `>= M` (plus `M` itself at a month-end close) from the full ledger visible at one new shared `as_of`, in one transaction, and upserts each row on `(account_id, year_month)`. When a backdated write precedes the account's earliest existing snapshot, the rebuild starts at the earliest existing snapshot month (`max(from_month, earliest_existing_snapshot_month)`) so no missing earlier months are fabricated. Rebuilds are idempotent and independent of event order. They never create rows for months without a snapshot, except the month being closed.
* **Month-end close.** A month `M` may only be snapshotted once `EOM(M) + WATERMARK_LAG < now` (`MonthNotClosed` otherwise). EventBridge Scheduler triggers the close for every active account shortly after month end.
* **Event-driven rebuild.** A `snapshot_worker` Lambda consumes `TransactionRecorded`, `TransactionReversed` and `TransactionDeleted` (via a Standard SQS queue + DLQ with a short batching window and partial batch failures; EventBridge rules only support static FIFO `MessageGroupId`s and ledger events touch 1–4 accounts, while full-ledger rebuilds inside `retry_on_occ` are idempotent and order-independent). When the affected business month is `<=` the account's latest snapshot month, it rebuilds from that month.
* **Nightly sweep.** A scheduled sweep rebuilds any account whose latest snapshot has non-empty terms (b) or (c). This repairs lost events. A non-zero "accounts repaired" metric signals event loss.

Snapshots are therefore a **cache** of the ledger. `current_balance` correctness never depends on the worker having run; only historical chart freshness does (eventually consistent, typically seconds).

### Positive Consequences

* No OCC contention between ledger writes and snapshot computation — no locks in either direction.
* `current_balance` is exact immediately after any record, amend or delete, in any month.
* Full monthly balance history enables trend queries, and it self-heals after backdated edits.
* Single source of truth: the ledger is authoritative; snapshots are explicit, watermarked projections.
* The ledger write path knows nothing about snapshots (clean bounded-context separation).
* `payment_accounts` stays free of mutable financial state.

### Negative Consequences / Trade-offs

* A balance read runs one snapshot lookup plus three bounded sums (terms (b) and (c) only cover rows written since `as_of`) and needs extra indexes.
* Historical snapshot values are eventually consistent after a backdated write.
* Operational overhead: a worker Lambda, a Standard SQS queue with DLQ, a month-end schedule and a nightly sweep.
* Newly created accounts have no snapshot until the first month-end close; balance derivation falls back to a full ledger scan for those accounts.

## Compliance & Invariants

* The `payment_accounts` table **must not** contain a `current_balance` column.
* All balance reads in the API layer **must** use the watermark formula above, in a single read-only transaction; direct balance fields on the account row are prohibited.
* Every snapshot row **must** satisfy SNAP-W. Snapshots **must** be produced only by a full-ledger rebuild, never by applying deltas.
* A snapshot for month `M` **must not** be created before `EOM(M) + WATERMARK_LAG`.
* Re-computation for the same `(account_id, year_month)` **must** upsert using the `UNIQUE` constraint, keep the persisted `id`, and set a new `as_of`.
* Ledger write paths **must** satisfy W1 and W2.
* EventBridge Scheduler **must** trigger the month-end close and the nightly sweep for every active account.
