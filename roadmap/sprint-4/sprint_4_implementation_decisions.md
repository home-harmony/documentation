# Sprint 4 — Implementation-Time Decisions (for ratification)

- **Status**: ✅ **Decided by the human 2026-12-09** — answer: "approve all recommended" (after the human's `IMP-4` input and the expanded `IMP-1`, `IMP-2`, `IMP-5`). `IMP-0` was decided earlier the same day.
- **Outcome per row**: `IMP-1` A · `IMP-2` A · `IMP-3` B · `IMP-4` D · `IMP-5` A · `IMP-6` B · `IMP-7` B · `IMP-8` A · `IMP-9` A · `IMP-10` A · `IMP-11` A · `IMP-12` C · `IMP-13` A · `IMP-14` A · `IMP-15` B · `IMP-16` A.
- **One refinement while writing the specs (flagged for the human)**: `IMP-12` C proposed marking a payment that was reversed before it was ledgerized as "no ledger needed". That shortcut races with a `LoanPaymentRecorded` already in flight (the ledger row could be written after the payment is marked), so it is **left out**; such a payment follows the normal path (ledgerize, then reverse) and, if it can never be ledgerized, ends in the `failed` state like any other.
- **Follow-up**: ADR-0008 and ADR-0009 amendments of 2026-12-09 (`Proposed`), spec revisions in [`loan-repayment.md`](../../../backend/specs/domain/loan-repayment.md) and [`ledger-immutability.md`](../../../backend/specs/domain/ledger-immutability.md) (`## Proposed Revisions`, awaiting approval), then code.
- **Why this sheet exists**: during Slices B2–B9 several behaviours were chosen while writing specs and code. They are recorded only in an `Approved` spec row, a tracker note in [`sprint_4_plan.md`](./sprint_4_plan.md) §10, or the code itself, but never on the Phase 0 decision sheet ([`sprint_4_decisions.md`](./sprint_4_decisions.md)) or in an ADR. This sheet gives each one its context, the options, pros and cons, and a recommendation, so it can be ratified or changed **before Phase 2 (frontend) builds on it**.
- **Scope**: backend behaviour only. Pure bugs found by the same review (e.g. the reversal not restoring `payment_due_day`, the ledger replay not re-sending `TransactionRecorded`) are fixes, not decisions, and are not listed here, except where a decision changes how they are fixed.
- **Door type**: *one-way* = hard to undo once production data or a shipped client depends on it; *two-way* = can change later without data migration. Under `S4-IMP-0` all schema changes stay two-way until the first production deploy.

---

## 1. How it was answered

The human replied `approve all recommended` on 2026-12-09. The answers were then written into the specs (changed rules listed under `## Proposed Revisions` until approved, so `spec_traceability` stays green), ADR-0008/0009 amendments (`Proposed`), the plan, and — after spec approval — the code.

---

## 2. Overview

All rows: **✅ decided 2026-12-09 = the ➡️ column**.

| ID | Question | Behaviour before the decision | ➡️ Recommended (= decided) | Door | Code change |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `IMP-0` | May migrations be edited in place? | Yes (`S4-P0-15` B), `000009` edited too | ✅ **Decided: A** — in place until the first production data | Two-way until prod | Docs only |
| `IMP-1` | May a loan be registered with balance `0`? | No (`> 0`) | **A** — keep `> 0` | Two-way | None |
| `IMP-2` | May the starting balance exceed the principal? | Yes | **A** — allow; UI confirm step | Two-way | None (frontend hint) |
| `IMP-3` | How is the due day of month stored and set? | Derived from `next_payment_date`, hidden | **B** — optional explicit `payment_due_day`, exposed in responses | Two-way | DTO + 1 column on payments |
| `IMP-4` | Which scheduled due date does a payment cover? | Date-based: early payments don't advance, late ones skip missed instalments | **D** — explicit `purpose: installment \| extra`; an instalment covers exactly one bank due date | Two-way | Domain + DTO + 1 column + `LN-18` |
| `IMP-5` | Who may record / reverse a payment? | `ViewLoans` + ledger rights; Child never | **A** — keep | Two-way | None |
| `IMP-6` | Can a `PaidOff` loan be edited? | No (every `PUT` → `409`) | **B** — allow field edits while status stays `PaidOff` | Two-way | Domain + `LN-08` |
| `IMP-7` | Which `paid_at` dates are accepted? | Any date | **B** — `opened_at ≤ paid_at ≤ today+1`, and not before the latest payment | Two-way | Domain + new `422` code |
| `IMP-8` | Which payment is "latest" for reversal? | Last **recorded** (`created_at`) | **A** — keep (coincides with `paid_at` order under `IMP-7` B) | Two-way | None |
| `IMP-9` | Is the strategy order fixed or re-ranked monthly? | Fixed at plan start | **A** — keep fixed | Two-way (nothing stored) | None |
| `IMP-10` | Precision of plan FX conversion | 2 dp half-even, min `0.01` | **A** — keep; fix tracker text ("4-dp") | Two-way | Docs only |
| `IMP-11` | SQS visibility timeout | 6 × function timeout (180 s / 360 s) | **A** — keep; fix docs ("60 s") | Two-way | Docs only |
| `IMP-12` | What happens to a payment that can never be ledgerized? | Republished every 15 min forever; oldest 500 first | **C** — attempt counter + terminal `ledger_failed` state | Two-way | Column + sweep + UI badge |
| `IMP-13` | Which loan name goes into a republished ledger row? | Current name | **A** — keep current name | Two-way | None |
| `IMP-14` | Clock injection in the `Loan` aggregate | `Utc::now()` wrappers used by handlers | **A** — remove wrappers, handlers pass `now` | Two-way | Refactor only |
| `IMP-15` | Plan where nothing ever pays off | `422 PLAN_HORIZON_EXCEEDED` | **B** — `200` with unpaid loans and per-loan flags | Two-way (nothing stored) | Engine + `LN-38/39` + error catalog |
| `IMP-16` | Editing a loan whose custom kind was deleted | Any `PUT` → `410 LOAN_KIND_DELETED` | **A** — check the kind only when it changes | Two-way | Repository + test |

---

## 3. Decisions in detail

### `IMP-0` — Editing migrations in place *(✅ decided by the human 2026-12-09)*

- **Context**: `S4-P0-15` B allowed in-place edits of `000010` and `000027`. During B2 and B9, `20260616000009_create_debt_loans.sql` was also edited (`payment_due_day SMALLINT NOT NULL CHECK (1..31)`, `CONSTRAINT debt_loans_same_currency`), and two new async index files were added (`20261209000001/2`), so the count is **44 migrations / 26 async indexes** — while the plan, ADR-0008 and `deployment/README.md` still say 42.
- **Decision (human)**: "It is now possible to edit migrations in place because the application is in development state, and re-creating database schema content is better to keep migrations clean."
- **Rule written from it**:
  1. Until the first production deploy with real user data, any `CREATE TABLE` / `CREATE INDEX` file may be edited in place; `ALTER TABLE` stays banned (`migration_invariants.rs`).
  2. Every in-place edit requires a **dev schema re-creation** (sqlx checksum verification fails otherwise) — [`aws-deployment-and-teardown.md` §4.4](../../deployment/aws-deployment-and-teardown.md#44-upgrading-an-existing-sprint-23-environment-to-sprint-4) procedure.
  3. New objects (indexes) may still be new files; `EXPECTED_MIGRATION_COUNT` follows.
  4. From the first production deploy on, migrations become append-only (one DDL per file).
- **Pros**: one clean `CREATE TABLE` per table; no `ALTER` chains DSQL handles poorly (no `ALTER COLUMN … SET NOT NULL`); `NOT NULL` columns without backfill.
- **Cons**: every edit costs a dev reset (seed data lost — re-run `migrate_runner`, grants); a shared dev cluster must be coordinated; the switch to append-only must not be forgotten (add it to the Sprint before the first prod deploy).
- **Follow-ups**: docs that still say 42 (plan `S4-P0-15`, C2, W0.1, rev. 5/6, B0; `0008:198`; `deployment/README.md:22,42`) → 44; `000009` added to `S4-P0-15`, ADR-0008 Change 8 and `database-schema.md`; "re-create dev schema" added to the B9 pending list. This decision also unlocks the extra columns proposed in `IMP-3` and `IMP-12`.

### `IMP-1` — Loan registered with a zero balance

#### Context

- **What the Phase 0 sheet said**: `S4-P0-8` — "`current_balance` ≥ 0" (`NonNegativeMoney`).
- **What was decided informally (2026-12-09, approving B2 / `LN-06`)**: at registration `current_balance` is `PositiveMoney`; `0.00` or a negative value → `422 NON_POSITIVE_AMOUNT`. After registration the stored balance is `NonNegativeMoney`, and only a payment can bring it to `0.00`, which sets `PaidOff` and emits `LoanPaidOff` (`LN-17`).
- **How the balance moves in this system**: the system never accrues interest on its own. `current_balance` changes only by (a) the principal part of a payment (down), (b) a reversal (back up). So the value typed at registration is the only place a balance enters the system; Sprint 4 has no manual correction (`LoanBalanceAdjusted` is a Sprint 5 stretch).
- **Status machine today**: `Active ↔ Paused` by `PUT`; `→ PaidOff` only by a payment; `PaidOff → Active` only by reversing that payment (`S4-P0-9`).

#### When would a user enter `0`?

| # | Situation | Realistic in Sprint 4? |
| :--- | :--- | :--- |
| 1 | Entering an already **closed** loan for history ("we paid off the car loan in 2024") | Yes, occasionally — for lifetime statistics |
| 2 | Loan paid off between the bank statement and data entry | Rare |
| 3 | **Revolving credit** (credit card, overdraft, credit line) currently at zero debt | Yes — but card linking (derived balance) is Sprint 5 (`S4-P0-2`); unlinked cards are entered as fixed-balance loans until then |
| 4 | Loan approved but not yet drawn | Rare; the user can register it when money is drawn |

#### What each option means in practice

| Aspect | **A** — `> 0` (current) | **B** — `0` allowed → born `PaidOff` | **C** — `0` allowed, stays `Active` |
| :--- | :--- | :--- | :--- |
| Closed loan for history (#1, #2) | Not possible | Possible | Possible, but shown as active |
| Revolving credit at 0 (#3) | Not possible until Sprint 5 linking | Wrong: a card with no debt is not "paid off", it can be used again | Correct semantics for revolving credit |
| Status machine | Unchanged | Second path into `PaidOff` (registration); `LoanPaidOff` emitted or not? If yes, Sprint 6 notifications fire for history; if no, `PaidOff` without event | `Active` loan on which every payment is an overpayment (`422 LOAN_OVERPAYMENT`) — nothing can be done with it except edit/delete |
| Reversal | Unchanged | A born-`PaidOff` loan has no payment to reverse, so it is `PaidOff` for ever — fine for history | n/a |
| Planner (`B8`) | Unchanged | Excluded (status `PaidOff`) | Must skip zero-balance loans explicitly (engine treats them as already paid off in month 0 and frees their minimum into the snowflake pool — a silent behaviour change) |
| Spec / code change | None | `LN-06`, `LN-17`, new rule; `register_at` branch; UI "closed loan" toggle | `LN-06`, engine rule (`LN-32..43`) |
| Portfolio totals (U1) | Unchanged | Closed loans must be filtered out of "total debt" | Zero rows in totals |

#### Pros and cons

- **A (current)**
  - Pro: every registered loan is a live debt; the status machine stays minimal; `LoanPaidOff` always means "a payment closed this loan"; nothing to filter in totals or plans.
  - Con: no history of closed loans; revolving credit with zero debt cannot be entered until Sprint 5.
- **B**
  - Pro: complete loan history, lifetime interest statistics later.
  - Con: a second way into `PaidOff`; event semantics must be decided; wrong for revolving credit; more UI states.
- **C**
  - Pro: the right model for revolving credit.
  - Con: for an instalment loan it is a meaningless state; changes engine behaviour; the real revolving-credit model is the Sprint 5 linked card (derived balance, no automatic `PaidOff`, `S4-P0-18`), which makes C unnecessary.

#### Recommendation

- **➡️ A for Sprint 4.** Neither closed-loan history nor revolving credit is a Sprint 4 goal, and relaxing a validation later needs no data migration (two-way door).
- Put on the Sprint 5 list: when B5 linking lands, a **linked** card loan takes its balance from the card account and must be registrable at `0` — the ADR-0014 revision decides whether `current_balance` is still an input for `balance_source = "linked_account"`. Closed-loan history (B) can be a later feature with its own status or flag (e.g. `is_historical`), not a reuse of `PaidOff`.

### `IMP-2` — Starting balance above the principal

#### Context

- **Fields**: `principal` (`PositiveMoney`, the amount originally borrowed, immutable after create, `S4-P0-9`) and `current_balance` (what is owed today, typed by the user at registration). Same currency for both (`422 CURRENCY_MISMATCH`, plus the `debt_loans_same_currency` CHECK).
- **Phase 0**: silent. The first `LN-06` draft listed it as an Open Question ("May `current_balance` exceed `principal`? A restriction would add a `422` and a test").
- **Decided informally (2026-12-09)**: allowed, without limit. `LN-06` now says "`current_balance > principal` is allowed (e.g. capitalized interest/penalties)".
- **Where each field is used**:
  - `current_balance`: payments (overpayment check `principal_portion ≤ current_balance`, `LN-14`), `PaidOff` detection, `suggested_split` interest, the payoff planner (B8 uses only `current_balance`), portfolio totals.
  - `principal`: display, the `LoanRegistered` event, and — in the frontend — any "progress" figure (`1 − balance / principal`). It does not influence any calculation on the backend.
- As explained in `IMP-1`, the system never accrues interest, so `balance > principal` can only arise at registration.

#### Real situations where the balance exceeds the principal

| Situation | Typical example |
| :--- | :--- |
| **Capitalized interest** during a grace or deferral period | Student loan or mortgage with payment holidays: unpaid interest is added to the debt |
| **Penalties and late fees** added to the debt | Moldovan consumer and microfinance (payday) loans after missed payments — the motivating case of ADR-0007 |
| **Restructuring / refinancing** that rolls arrears into the new balance, keeping the original contract amount as `principal` | Bank restructuring after hardship |
| **Negative amortization** before registration | A loan whose instalment was below the interest for months |
| **Credit card over its limit** (if the user enters the limit as `principal`) | Fees push the balance above the limit |

#### Risk on the other side

- **Typos**: `100000` instead of `10000` is accepted silently. It inflates portfolio totals and makes the planner show a payoff years too late. The user notices only by looking at the numbers.
- **UI arithmetic**: a progress bar computed as `1 − balance / principal` goes negative; U1 must clamp it and show "balance above the original amount" instead (computed from decimal strings, no float math — Phase 2 rule).
- **Non-UI clients**: ADR-0018 plans AI-driven actions that call the same REST API. A confirm step that exists only in the Angular dialog does not protect loans created by an agent.

#### Options

| | **A** — allow, no limit (current) | **B** — reject `balance > principal` | **C** — allow up to a factor (e.g. `≤ 2 × principal`) | **D** — allow, and the server returns a non-blocking warning |
| :--- | :--- | :--- | :--- | :--- |
| Legitimate cases above | All accepted | All rejected; user must enter a fake principal | Most accepted; heavy penalty cases rejected | All accepted |
| Typo protection | Only a UI confirm | Full | Partial (catches ×10 typos, not ×1.5) | UI confirm for every client: response carries `warnings: ["BALANCE_EXCEEDS_PRINCIPAL"]` |
| Backend change | None | New `422` code + test | New `422` code + arbitrary constant | New optional `warnings` array on `LoanResponse` (first use of this pattern in the API) |
| Frontend change (U1) | Confirm step | Error message | Error message | Show the warning; confirm before save (dialog can check locally before submit) |

#### Pros and cons

- **A**: Pro — never blocks real debt; no API change. Con — protection only in the web UI.
- **B**: Pro — simplest invariant. Con — rejects exactly the high-penalty loans the Debt Planner was built for (ADR-0007); users would falsify `principal`, which is worse data than a typo.
- **C**: Pro — catches gross typos. Con — any factor is arbitrary and still rejects real cases; a user hitting the limit has no way forward.
- **D**: Pro — same freedom as A, and every client (web, future AI agent) learns about the unusual value. Con — a new response pattern to design and document; slightly more work (≈ 0.25 d).

#### Recommendation

- **➡️ A for Sprint 4**, with a U1 confirm step when `current_balance > principal` and a clamped progress figure.
- Move to **D** when the first non-UI client (ADR-0018 agent actions) can create loans; until then D adds API surface that only the web UI would read. Two-way door either way.

### `IMP-3` — Due day of month (`payment_due_day`)

- **Context**: Phase 0 (`S4-P0-9`) only said "advance one month while `next_payment_date <= paid_at`". The spec's open question ("31 Jan → 28 Feb → 28 Mar drift?") was decided on 2026-12-09: a hidden column `debt_loans.payment_due_day` (`1..=31`) is **derived** from `next_payment_date.day()` at registration and whenever a `PUT` changes `next_payment_date`; each advance resolves to `min(payment_due_day, last_day_of(month))`, so 31 Jan → 28 Feb → 31 Mar → 30 Apr.
- **Problems with the current form**:
  1. A user who edits `next_payment_date` to 28 Feb (because that is when the bank expects it) turns a day-31 anchor into 28 for ever.
  2. The field is not in `LoanResponse`, so the UI cannot show "due on the 31st (last day in short months)".
  3. Reversal restores `next_payment_date` but not `payment_due_day` (review bug): after a `PUT` between the payment and its reversal, date and anchor disagree.
- **A (current)**: derived and hidden.
  - Pro: no new API field; works for ~95 % of loans (due day ≤ 28).
  - Con: the three problems above.
- **B**: optional `payment_due_day` (`1..=31`) on `POST /loans` and `PUT /loans/{id}`; when omitted it is derived as today; always returned in `LoanResponse`; `LoanPayment` stores `prev_payment_due_day` and reversal restores both (column edited in place under `IMP-0`).
  - Pro: fixes all three; the user states the contract day explicitly; tiny change.
  - Con: one more input on the Register/Edit dialog (can stay under "advanced"); validation that `next_payment_date.day()` is consistent with the anchor (`min(anchor, last_day)`), else `422`.
- **C**: plain "add one month" (drop the anchor).
  - Con: the drift the spec explicitly rejected.
- **D**: anchor to `opened_at.day()`.
  - Con: many loans open on a different day than they fall due; wrong more often than A.
- **➡️ B.** Reinforced by the human's `IMP-4` input: the due day is fixed by the bank in the loan contract, so it should be entered as such, not inferred from whichever date was typed last.

### `IMP-4` — Early payment and `next_payment_date`

- **Context**: `S4-P0-9` says "advance month-by-month while `next_payment_date <= paid_at`". The first `LN-18` draft contradicted itself (a payment on 10 Dec advanced a 15 Dec due date, one on 14 Dec did not); the approved rule settled on: **a payment before the due date does not advance it**.
- **Human input (2026-12-09)**: "Paying a few days early is the normal case, but the next payment day is set up by the bank during loan initiation."
- **What that means for the model**: `next_payment_date` is a point on the **bank's repayment schedule**, fixed by the contract (the anchor day is `payment_due_day`, `IMP-3`). The question is therefore not "how far did `paid_at` pass the due date?" but "**which scheduled instalment does this payment cover?**". The payment's date only matters for history and for the ledger row; it must not decide where the schedule goes.
- **What the current rule does wrong under that model**:
  1. **Early payment** (paid 10 Dec for 15 Dec): the date stays 15 Dec, so the instalment looks unpaid. On the next early payment (12 Jan) it advances only to 15 Jan — the schedule stays one instalment behind as long as the family pays early, which is the normal case.
  2. **Late payment** (Dec instalment missed, one instalment paid on 20 Jan): the catch-up loop skips both 15 Dec and 15 Jan and lands on 15 Feb, although only one instalment was paid. A missed instalment disappears from view; any Sprint 5–6 "overdue" reminder would never fire.
  3. **Extra prepayment** (an additional 2 000 on 3 Dec on top of the instalment): correctly does not advance — the only case the date rule gets right by design.
- **A (current)**: date-based — advance past every due date `<= paid_at`.
  - Pro: no extra input; extra prepayments never move the schedule.
  - Con: wrong for early payments (1) and late payments (2), i.e. for most real payments.
- **B**: date window — an instalment-sized payment (`amount >= monthly_payment`) made in the month before the due date covers it; the late catch-up of A still applies.
  - Pro: fixes early payments.
  - Con: keeps problem (2); two conditions to explain; a payment just under `monthly_payment` (lowered instalment not edited yet) does not advance.
- **C**: **instalment-based, implicit** — a payment with `amount >= monthly_payment` covers exactly **one** scheduled due date (the earliest unpaid, i.e. the current `next_payment_date`) and advances one period on the bank's anchor day; smaller payments do not move the schedule; `paid_at` plays no role.
  - Pro: follows the bank schedule for early **and** late payments; a missed instalment stays visible (`next_payment_date < today` = overdue); simple rule.
  - Con: guesses intent from the amount — an extra prepayment of `>= monthly_payment` (e.g. 2 000 extra) wrongly covers the next instalment; an instalment split into two transfers (150 + 100 for 250) never advances.
- **D**: **instalment-based, explicit** — the payment carries `purpose: "installment" | "extra"` (wire values as written into the spec; default chosen by the UI: `"installment"` when `amount >= monthly_payment`, otherwise `"extra"`; the user can switch it in the Record payment dialog). An `instalment` covers exactly one scheduled due date and advances one period on the anchor day; an `extra` never moves the schedule. `paid_at` plays no role.
  - Pro: everything C gives, without guessing — large extra prepayments and split instalments are recorded as what they are; the stored `purpose` also gives Sprint 5–6 a clean basis for "instalments paid on time" statistics and overdue reminders.
  - Con: one more field in the API (`RecordLoanPaymentRequest` and the payment response; not on `LoanPaymentRecorded`, the ledger does not need it) and one more column on `debt_loan_payments` (in place under `IMP-0`); one more control in the U2 dialog; split instalment = record the first part as `extra`, the last part as `instalment`.
- **E**: keep A and let the user fix the date with `PUT`.
  - Con: manual work after almost every payment.
- **Unchanged under every option**: `prev_next_payment_date` (plus `prev_payment_due_day` from `IMP-3`) is stored on the payment, so reversal restores the schedule exactly.
- **Spec impact**: `LN-18` is rewritten (cases: early, on time, late with a missed instalment, extra, split); `S4-P0-9` and ADR-0008 Change 7 get an amendment; `suggested_split` is unaffected.
- **➡️ D** (C if you prefer no new field; it is right for every payment except an extra prepayment of at least one instalment). Combine with `IMP-3` B so the anchor day is the bank's contract day, entered explicitly.

### `IMP-5` — Who may record and reverse a payment (`LN-20` "Option 1")

#### Context

- **Phase 0 (`S4-P0-6` A)**: reading debt data reuses `ViewLoans`; loan and kind CRUD needs the new role-locked capability `ManageLoans` (Owner/Member, never Guest or Child); recording or reversing a payment needs `ViewLoans` **plus ledger rights on the payer account**, through the same function the ledger uses (`ledger::authorize_account_recording`, rules `LD-12`/`LD-21`).
- **What was open**: the first `LN-20` draft tested only Owner/Member/Child, so it never said what a **Guest** may do, nor whether authorization or loan state is checked first.
- **Decided informally (2026-12-09, "Option 1" while approving B3)**: Guests are treated exactly like any other actor by the ledger rights function, and authorization runs first. The alternative considered then ("Option 2") was to keep payments for Owner/Member only — option B below.

#### Building blocks

- **Roles and capabilities** (`shared_kernel/authz.rs`): Owner and Member hold every recording right and `ViewLoans`; **Child** holds only `RecordOwnTransactions`/`ManageOwnAccounts` (no `ViewLoans`, no `RecordAnyTransaction`); a **Guest** holds nothing by default and gets any of the 8 `GuestPermission` flags the Owner grants (`view_loans`, `record_own_transactions`, `record_any_transaction`, …). `ManageLoans` is not grantable to Guests.
- **Ledger rights on an account** (`authorize_account_recording`): allowed if the actor has `RecordAnyTransaction`, or has `RecordOwnTransactions` **and owns** that account. The same function guards ordinary expenses and transfers in the ledger.
- **Check order for `POST /loans/{id}/payments` and `…/reverse`**:
  1. HTTP route gate: `ViewLoans` → else `403`.
  2. Domain: `ViewLoans` again, then ledger rights on the payer account → else `403 INSUFFICIENT_ROLE`.
  3. Only then loan state: deleted → `410 LOAN_DELETED`; `Paused`/`PaidOff` → `409 LOAN_NOT_ACTIVE`; account deleted → `AccountDeleted`; currency, split, overpayment → `422`.
  Because authorization comes first, a caller without rights learns nothing about whether the loan exists or what state it is in.
- **Reversal** checks ledger rights against the **original payment's source account** (not against who recorded it), then "latest only", "not already reversed", loan not deleted. `reversed_by` is stored for audit.

#### Full matrix under the current rule (A)

| Actor | Read loans, kinds, plan | Create / edit / delete loans and kinds | Pay from **own** account | Pay from **another member's** account | Reverse the latest payment |
| :--- | :---: | :---: | :---: | :---: | :---: |
| Owner | ✅ | ✅ | ✅ | ✅ | ✅ any |
| Member | ✅ | ✅ | ✅ | ✅ | ✅ any |
| Child | ❌ | ❌ | ❌ (no `ViewLoans`) | ❌ | ❌ |
| Guest `[]` | ❌ | ❌ | ❌ | ❌ | ❌ |
| Guest `[view_loans]` | ✅ | ❌ | ❌ | ❌ | ❌ |
| Guest `[view_loans, record_own_transactions]` | ✅ | ❌ | ✅ | ❌ | ✅ only if the payment came from the Guest's own account |
| Guest `[view_loans, record_any_transaction]` | ✅ | ❌ | ✅ | ✅ | ✅ any |
| Guest `[record_any_transaction]` (no `view_loans`) | ❌ | ❌ | ❌ | ❌ | ❌ |

#### Scenarios

1. **Grandmother pays part of the mortgage from her own account.** She is a Guest with `view_loans` + `record_own_transactions` and owns an account in the family. A: allowed, recorded with `recorded_by` = her. B: impossible — an Owner must record it on her behalf, from an account she does not own.
2. **A trusted helper keeps the books** (Guest with `record_any_transaction`): in the ledger they can already record an expense from the Owner's salary account. A: they can also record the loan instalment from that account and undo it. B: they can record the expense but not the loan payment — the same money movement, different rule.
3. **Member B reverses Member A's payment.** A: allowed (Member has `RecordAnyTransaction`), audited via `reversed_by`. This matches the ledger, where a Member may amend another member's transactions.
4. **A teenager (Child) repays a `family_loan` to the parents.** Denied under A and B because a Child cannot see family debts at all (`ViewLoans` is denied for Child by design — privacy of household debt). The teen can still record an ordinary transfer in the ledger.
5. **An attacker inside the family probes loan IDs.** With auth first, a Guest without `view_loans` gets `403` for every ID; with state first, `404` vs `410` would reveal which loans exist.

#### Options

- **A — Option 1 (current)**: payments and reversals follow ledger rights, for any role that has `ViewLoans`.
  - Pro: one rule for all money movement (ledger and debt behave the same); enables Guest payers (scenarios 1–2); no new permission; no existence leak.
  - Con: a payment **lowers the loan balance** — effectively a write on the loan — by an actor who may not edit the loan (`ManageLoans`). The write is bounded: only down, only through the split invariant, never above the balance, attributed (`recorded_by`) and reversible. A Guest with `record_any_transaction` can undo an Owner's payment.
- **B — Option 2**: payments and reversals additionally require `ManageLoans` (Owner/Member).
  - Pro: only full members change loan balances; the simplest mental model ("Guests read debts, members manage them").
  - Con: inconsistent with the ledger (scenario 2); Guest payers impossible (scenario 1); narrowing again later is easy, widening later is also easy — but frontend U2 would be built for the narrower rule.
- **C — A for recording, narrower for reversal**: reversal requires `ManageLoans` **or** being the member who recorded the payment.
  - Pro: Guests can pay, but only household managers (or the payer themself) can undo someone else's payment — reversal is the more dangerous action because it silently re-opens debt.
  - Con: one more rule, one more `403` case and test; differs from the ledger, where amend/delete follow the same rights as recording (`LD-21`).
- **D — A plus a new grantable `GuestPermission::RecordLoanPayments`**: Guests need an explicit "may pay loans" flag besides their ledger rights.
  - Pro: the Owner opts in to Guest loan payments deliberately.
  - Con: a 9th Guest flag, invite/role-change UI and i18n changes in the family feature; `S4-P0-6` chose "no new `GuestPermission`".

#### Recommendation

- **➡️ A.** It keeps debt payments identical to every other money movement the same person may already record, and the extra power is bounded and audited.
- Choose **C** if you expect Guests to be less trusted than their ledger rights suggest; it is a small, two-way change (code and one spec rule, no data).
- All options are two-way doors: permissions are JSON on `family_members`, and the rule lives in code. The only lock-in is the U2 dialog, which shows the payer-account picker filtered by these rights.

### `IMP-6` — Editing a `PaidOff` loan

- **Context**: `PUT /loans/{id}` is a full replacement that always carries `status`. `validate_status_transition` allows only `Active ↔ Paused` (and same-state for those two), so **`PaidOff → PaidOff` is rejected** and a paid-off loan can never be renamed or have its lender or kind corrected. A unit test pins this deliberately; `LN-08` and `S4-P0-9` do not mention the case.
- **A (current)**: paid-off loans are frozen.
  - Pro: a closed contract stays as it was; simplest.
  - Con: a typo in a paid-off loan's name or kind is permanent (only delete, which hides history).
- **B**: allow `PUT` when `status` stays `PaidOff`; all editable fields may change except that `status` cannot leave `PaidOff` (still only via reversal).
  - Pro: corrections possible; rule is simple ("status transitions are restricted, fields are not").
  - Con: editing `rate`/`monthly_payment` on a closed loan is meaningless but harmless (it is excluded from plans).
- **C**: B, but only descriptive fields (`name`, `lender`, `loan_kind_id`, `expected_payoff_date`).
  - Pro: closed financial terms stay frozen.
  - Con: needs a per-field rule and error.
- **➡️ B** (C if you want financial terms frozen).

### `IMP-7` — Accepted `paid_at` range

- **Context**: nothing restricts `paid_at`. A payment dated `2099-01-01` is accepted and (under today's `IMP-4` rule) moves `next_payment_date` to 2099; a payment dated before `opened_at` is accepted. Back-dated payments (earlier than an already recorded one) are accepted too, while the `remaining_balance` chain follows **recording** order — so the history list, sorted by `paid_at`, can show remaining balances out of sequence.
- **A (current)**: any date.
  - Pro: no rejection of odd but legitimate data entry.
  - Con: typos in the year corrupt the schedule; history can look non-monotonic.
- **B**: `opened_at ≤ paid_at ≤ today_utc + 1 day` (tolerance for UTC+14) **and** `paid_at ≥` the latest non-reversed payment's `paid_at` → `422 INVALID_PAYMENT_DATE` (new code, EN/RU in U0).
  - Pro: catches typos; recording order equals date order, so `remaining_balance` reads correctly and "latest" (`IMP-8`) is unambiguous.
  - Con: a forgotten older payment cannot be inserted afterwards; workaround: reverse the newer one, enter the older, re-enter the newer.
- **C**: only the range check (`opened_at ≤ paid_at ≤ today+1`), back-dating allowed.
  - Pro: catches typos, keeps flexibility.
  - Con: history ordering issue remains.
- **➡️ B.**

### `IMP-8` — "Latest" payment for reversal

- **Context**: `S4-P0-5` says "only the latest non-reversed payment"; the code defines latest as **last recorded** (`ORDER BY created_at DESC, id DESC`).
- **A (current)**: recording order. Pro: it is the order the `remaining_balance` chain was built in, so undoing it is always exact. Con: may differ from what the user sees in a list sorted by `paid_at` (only when back-dating is allowed).
- **B**: latest by `paid_at`. Con: reversing a back-dated payment in the middle of the chain breaks `remaining_balance` of later payments — the very reason for "latest only".
- **➡️ A.** With `IMP-7` B both orders coincide and the question disappears.

### `IMP-9` — Strategy order fixed at plan start

- **Context**: `S4-P0-11` defines the sort keys (Avalanche: rate desc, balance asc, `loan_id`; Snowball: balance asc, rate desc, `loan_id`) but not *when* they are evaluated. `LN-35` (approved) fixes the order **once, from the starting balances**.
- **A (current)**: fixed order.
  - Pro: classic Snowball ("list once, smallest first"); predictable — the per-loan payoff order table in U3 is the order the user follows; Avalanche is unaffected (rates do not change).
  - Con: with very different interest rates, a loan that started larger may become smaller mid-plan and Snowball no longer targets the smallest current balance.
- **B**: re-rank every month on current balances.
  - Pro: "always the smallest balance now".
  - Con: targets can flip back and forth; harder to explain and to present as an order table; small gain.
- **➡️ A.**

### `IMP-10` — Plan FX conversion precision

- **Context**: `S4-P0-14` says "convert with the latest stored rate"; the code converts each loan's balance and minimum to the home currency, **rounding half-even to 2 dp, with any non-zero amount floored at `0.01`**. The B9 tracker note says "4-dp precision", which is wrong.
- **A (current)**: 2 dp + `0.01` floor. Pro: matches the engine (interest rounded to cents); a tiny loan never vanishes. Con: up to ±0.005 per converted value.
- **B**: 4 dp. Con: the engine works in cents anyway; mixed precision in one simulation.
- **➡️ A**; correct the tracker and add the rounding to `LN-45` and `api-design.md`.

### `IMP-11` — SQS visibility timeout

- **Context**: plan `S4-P0-12`, the decision sheet, ADR-0009 and `event-storming.md` say "visibility timeout 60 s". SAM sets **180 s** (`ledger_events`, 30 s function timeout) and **360 s** (`debt_events`, 60 s timeout) — the AWS guidance of 6 × the function timeout, which avoids duplicate processing while a batch is still running.
- **A**: keep SAM, fix the four docs. **B**: set 60 s. Con: shorter than 6 × timeout → more redeliveries during retries.
- **➡️ A.**

### `IMP-12` — Payments that can never be ledgerized

- **Context**: the sweep republishes every payment with `linked_transaction_id IS NULL` older than 10 min, oldest first, at most **500 rows per run** (`SWEEP_SCAN_LIMIT`). If the payer account is soft-deleted after the payment commits (the `FOR KEY SHARE` lock does not block a soft-delete), `ledger_events` fails with `AccountDeleted` every time: 5 receives → DLQ, and the sweep republishes it again 15 min later, for ever. Both alarms stay red, and 500 such rows would stop newer payments from ever being republished. The same applies to a payment reversed before it was ledgerized (net effect zero, but it still waits for a ledger row).
- **A (current)**: endless republish.
  - Con: no terminal state; permanent alarms; head-of-line blocking.
- **B**: add `last_republished_at`, order the sweep by it (`NULLS FIRST`).
  - Pro: fair, no head-of-line blocking.
  - Con: still retries for ever; alarms never clear.
- **C**: add `ledger_attempts` (+ `last_republished_at`); after N sweeps (e.g. 8 ≈ 2 h) mark the payment `ledger_status = "failed"` and stop republishing; `GET /loans/{id}/payments` shows `ledger_status: "pending" | "ledgerized" | "failed"`; the runbook (§4.8) says how to fix (restore the account and reset the counter, or reverse the payment). A payment reversed before ledgerization is marked "no ledger needed" (both rows skip the ledger).
  - Pro: bounded work, alarms reflect real state, user sees the problem.
  - Con: new state in the API (`U0` i18n), columns edited in place (`IMP-0`), a PG test.
- **D**: make `accounts_service` refuse to delete an account with pending loan payments.
  - Pro: prevents the cause.
  - Con: `accounts` would read `debt` tables — an import edge ADR-0023 forbids; the race window remains.
- **➡️ C.** Related review fix (not a decision): the ledger row's idempotency key is the raw `payment_id`, so a family member can pre-empt it via `POST /transactions` with that UUID; deriving it with a domain separator (as `derive_reversal_idempotency_key` does) needs an `LD-28` wording change and closes the other way into this state.

### `IMP-13` — Loan name on a republished ledger row

- **Context**: `LoanPaymentRecorded` carries `loan_name` (`U0-A`). The sweep rebuilds the event from the database with the loan's **current** name; the ledger's replay check ignores `description` for loan payments, so a rename between payment and republish does not cause a conflict (PG test exists).
- **A (current)**: current name. Pro: no extra column; the ledger row shows the name the family uses now. Con: if a rename happens before ledgerization, the row shows the new name rather than the name at payment time.
- **B**: store `loan_name` on the payment row. Pro: exact historical name. Con: one more column for a rare race; the ledger description is not a legal record.
- **➡️ A.**

### `IMP-14` — Clock injection

- **Context**: `S4-P0-8` and ADR-0008 Change 5 say "the aggregate never calls `Utc::now()`". `Loan` has `_at(…, now)` methods (used by the tests) **and** convenience wrappers that call `Utc::now()`; the HTTP handlers use the wrappers (`register`, `record_payment`, `reverse_latest_payment`).
- **A**: delete the wrappers; handlers pass `now` (as the event consumers already do). Pro: matches the ADR; one code path for tests and production. Con: a small refactor.
- **B**: keep the wrappers and narrow the ADR ("the `_at` methods never read the clock"). Con: two paths; production runs code the Layer 1 tests do not call.
- **➡️ A.**

### `IMP-15` — A plan in which nothing ever pays off

- **Context**: `S4-P0-11` says "`422 PLAN_HORIZON_EXCEEDED` only if nothing pays off at all; otherwise report unpaid loans". `LN-39` says a single loan at 36 % with a 250.00 minimum and no extra returns `negative_amortization == true` — but by `LN-38`(a) that input returns the `422`, so `LN-39` cannot hold as written; its test asserts the error and checks the flag on a different portfolio.
- **A**: keep the `422`, reword `LN-39` to use a portfolio where something pays off.
  - Pro: no API change.
  - Con: the case where the warning matters most (the only loan grows for ever) shows a generic error instead of "this loan never pays off at this payment".
- **B**: always `200`; loans that never pay off have `payoff_month: null` and `negative_amortization: true`; drop `PLAN_HORIZON_EXCEEDED` from the catalog.
  - Pro: the U3 warning works for every portfolio; one code path in the UI; frontend has not started, so no client breaks.
  - Con: changes `LN-38`(a), `LN-39`, `api-design.md`, and the Sprint 4 error list.
- **C**: keep the `422` but add per-loan flags in an error extension (like `missing_pairs`).
  - Con: the UI must render a plan-like result from an error body.
- **➡️ B.**

### `IMP-16` — Editing a loan whose custom kind was deleted

- **Context**: `LN-05` says loans keep a soft-deleted kind. But `PUT /loans/{id}` always carries `loan_kind_id`, and every update re-checks that the kind is active (`lock_active_loan_kind`, `validate_loan_kind`), so once kind K is deleted, **pausing, renaming or changing the rate of any loan of kind K returns `410 LOAN_KIND_DELETED`** unless the user also switches kind. Payments still work.
- **A**: check the kind only when `loan_kind_id` changes.
  - Pro: matches `LN-05`'s intent; deleting a kind never blocks unrelated edits.
  - Con: such loans keep showing a deleted kind (UI shows it struck through).
- **B (current)**: force a kind change on the next edit; add this to `LN-05`.
  - Con: surprising `410` on an unrelated edit.
- **C**: forbid deleting a kind that active loans use (`409 LOAN_KIND_IN_USE`).
  - Pro: no orphaned kinds.
  - Con: the user must re-kind every loan before deleting; contradicts `S4-P0-7` ("historical loans keep their FK").
- **➡️ A**, with a Layer 2b test for the unchanged-kind case.

---

## 4. Follow-up

| Step | Work | Status |
| :--- | :--- | :--- |
| 1 | Answers recorded here; pointer in [`sprint_4_decisions.md`](./sprint_4_decisions.md) | ✅ 2026-12-09 |
| 2 | ADR-0008 amendment 2026-12-09 (`IMP-1`–`IMP-4`, `IMP-6`–`IMP-8`, `IMP-14`, `IMP-16`) and ADR-0009 amendment 2026-12-09 (`IMP-11`–`IMP-13`, ledger key, replay events) as `Proposed` | ✅ accepted 2026-12-09 |
| 3 | Spec revisions under `## Proposed Revisions` in `loan-repayment.md` (`LN-05`, `LN-06`, `LN-07`, `LN-08`, `LN-16`, `LN-18`, `LN-21`, `LN-28`, `LN-38`, `LN-39`, `LN-45`, `LN-47`, new `LN-49`–`LN-51`) and `ledger-immutability.md` (`LD-28`, `LD-29`, `LD-31`) | ✅ approved 2026-12-09 |
| 4 | Code + tests, migrations edited in place (`IMP-0`) | ✅ 2026-12-09 (offline + Docker PG16 green, uncommitted); dev schema re-creation pending |
| 5 | Sync `api-design.md`, `database-schema.md`, deployment runbook, plan tracker; frontend U0–U2 scope (`payment_due_day`, payment `purpose`, `ledger_status: "failed"`, `INVALID_PAYMENT_DATE`, `INVALID_PAYMENT_DUE_DAY`, `PLAN_HORIZON_EXCEEDED` removed) | ✅ backend docs; frontend scope listed in the plan tracker |
