# Bounded Contexts & Domain Aggregates — FamilyLedger

```
┌─────────────────────────────────────────────────────────────────────────┐
│                           FamilyLedger                                   │
│                                                                           │
│  ┌──────────────────┐  ┌──────────────┐  ┌──────────────────────────┐   │
│  │  Identity &      │  │  Ledger      │  │  Debt Planner            │   │
│  │  Family          │  │  Core        │  │  (Loan Optimizer)        │   │
│  └──────────────────┘  └──────────────┘  └──────────────────────────┘   │
│                                                                           │
│  ┌──────────────────┐  ┌──────────────┐  ┌──────────────────────────┐   │
│  │  Payment Cards   │  │  Recurring   │  │  Budget & Limits         │   │
│  │  & Accounts      │  │  Payments    │  │                          │   │
│  └──────────────────┘  └──────────────┘  └──────────────────────────┘   │
│                                                                           │
│  ┌──────────────────┐  ┌──────────────┐                                  │
│  │  Future Planning │  │Notifications │                                  │
│  └──────────────────┘  └──────────────┘                                  │
└─────────────────────────────────────────────────────────────────────────┘
```

### Code mapping (`backend/domain/src/`, [ADR-0023](../decisions/0023-domain-crate-bounded-context-modules.md))

| Bounded context | Module | May import |
| :--- | :--- | :--- |
| (shared) | `shared_kernel` | nothing |
| Identity & Family | `family` | `shared_kernel` |
| Payment Cards & Accounts | `accounts` | `shared_kernel` |
| Ledger Core | `ledger` | `shared_kernel`, `accounts` |
| Debt Planner *(Sprint 4, B0)* | `debt` | `shared_kernel`, `accounts`, `ledger` |
| Debt Planner — payoff engine *(Sprint 4, B7)* | `debt::repayment` (sub-module) | `shared_kernel` only (own `RepaymentError` since Sprint 6 B0) |
| Currency & Exchange Rates *(Sprint 5)* | `fx` | `shared_kernel` |
| Recurring Payments *(Sprint 6, B0)* | `recurring` | `shared_kernel`, `accounts`, `ledger` |
| Budget & Limits *(Sprint 6, B0)* | `budget` | `shared_kernel`, `ledger`, `recurring`, `debt` |
| Future Planning *(Sprint 6, B0)* | `planning` | `shared_kernel`, `accounts`, `ledger` |

`ledger` never imports `debt`; `debt` never imports `recurring`, `budget` or `planning` (ADR-0023 amendment 2026-12-14). All rows are enforced by `domain/tests/module_boundaries.rs`. Notifications has no module yet.

**Errors and events per context** (Sprint 6 B0, `S6-P0-4` A): each module owns `errors.rs` (`FamilyError`, `AccountsError`, `LedgerError`, `DebtError`, `FxError`) and, where it emits events, `events.rs` (`FamilyEvent`, `AccountsEvent`, `LedgerEvent`, `DebtEvent`). The crate-root `DomainError` keeps the shared variants (money, currency, account/category lookups, idempotency, role, invariant, internal) and wraps the rest as `DomainError::Debt(DebtError::…)` etc.; the root `DomainEvent` is an untagged wrapper (`DomainEvent::Ledger(LedgerEvent::…)`). Wire codes and event JSON are unchanged (`event_wire_format` goldens, `api/src/errors.rs` table). An event belongs to the context that **emits** it: `LoanPaymentLedgerized` and `LoanPaymentReversalLedgerized` are `LedgerEvent`s, because the ledger builds them and does not import `debt`. The root modules import context modules only for the wrapper variants (`module_boundaries.rs`). Specs keep writing `DomainError::X` / `DomainEvent::X`, which means the variant wherever it lives ([`specs/README.md`](../../backend/specs/README.md)).

*Sprint 6 B0*: `recurring`, `budget` and `planning` are skeletons (aggregates land in B1, B3 and B5). Cross-context reads go through consumer-owned ports, implemented in `infrastructure`:
- `debt::ports::LinkedObligationsReader` (`obligations_by_loan(family_id) -> HashMap<LoanId, NonNegativeMoney>` and `linked_insurance_counts(family_id) -> HashMap<LoanId, u32>`) — monthly linked-insurance share and active linked-insurance count per loan, one read-only SQL query per family (`DsqlLinkedObligationsReader`; a loan without insurance is absent, read as `0`).
- `debt::ports::SurplusReader::current_month_surplus(family_id, today) -> Option<SurplusView>` — the current month's TDS for the planner, so `debt` does not import `budget` (`DsqlSurplusReader`, Sprint 6 B4, delegating to `budget::compute_true_disposable_surplus`).
- `budget::ports::{MonthlySpendingReader, BudgetLoanReader}` — consumer-owned read-only ports (`DsqlMonthlySpendingReader`, `DsqlBudgetLoanReader`, Sprint 6 B4) loading non-reversed monthly `expense`/`loan_payment` rows and `Active`/`Paused` loans for `spent`, `loan_payments`, and TDS evaluation.
- `recurring::ports::LoanLinkReader::linked_loan(family_id, loan_id) -> Option<LinkedLoanView>` — the loan an insurance links to, as `recurring`'s own view (never `debt::Loan`). Shape only; implementation B2.

---

## 1. Identity & Family Context

### Responsibility
User identity mapping from AWS Cognito `sub`, family workspace aggregate root, and role-based permissions.
*Note: A single user may belong to multiple families. `family_id` for a request comes from the `X-Family-Id` request header (validated by middleware), not from a JWT claim.*

### Aggregates & Entities
- **`Family` (Aggregate Root)**: `id: FamilyId`, `name: FamilyName`, `home_currency: CurrencyCode`, `members: Vec<FamilyMember>`, `invite_tokens: Vec<InviteToken>`, `created_at: DateTime<Utc>`, `deleted_at: Option<DateTime<Utc>>`
- **`FamilyMember`**: `id: MemberId`, `family_id: FamilyId`, `user_id: UserId`, `display_name: MemberDisplayName`, `role: Role`, `permissions: Vec<GuestPermission>`, `relationship: Option<Relationship>`, `joined_at: DateTime<Utc>`, `deleted_at: Option<DateTime<Utc>>`
  - *Note: `permissions` is only relevant when `role = Guest` (empty `[]` for predefined roles, whose `FamilyMemberCapability` set is derived directly from `Role` when constructing `FamilyActor`).*
- **`InviteToken`**: `id: InviteId`, `token_hash: InviteTokenHash`, `family_id: FamilyId`, `role: Role`, `permissions: Vec<GuestPermission>`, `relationship: Option<Relationship>`, `created_by: MemberId`, `created_at: DateTime<Utc>`, `expires_at: DateTime<Utc>`, `used: bool`

### Permissions, Capabilities & Roles
`GuestPermission` flags (only configurable for `Role::Guest` members; mapped 1:1 into `FamilyMemberCapability`):
- `RecordOwnTransactions` — record/amend/delete transactions on own accounts
- `RecordAnyTransaction` — record/amend/delete on any family account and manage custom categories
- `ViewAllTransactions` — see all family transactions, not just own
- `ViewAllAccounts` — see all family accounts, not just own
- `ManageOwnAccounts` — add/edit/delete own payment instruments
- `ViewLoans` — see loans and debt repayment plans (writing loans and kinds needs `FamilyMemberCapability::ManageLoans`, Owner/Member only — Sprint 4)
- `ViewBudget` — see monthly budget and envelopes
- `ViewReports` — see analytics and family-level summaries
- `ViewRecurring` — see recurring payments and their records *(Sprint 6, `FM-35`)*
- `ViewGoals` — see savings goals and their contributions *(Sprint 6, `FM-38`)*

Role-fixed `FamilyMemberCapability` rights (never delegatable to `Role::Guest`; the role-locked names are rejected as `GuestPermission` values, `FM-42`):
- `ViewFamilyWorkspace` — read family profile and active member roster (all active members)
- `ManageFamily` — update family profile, invite members, change roles, remove members (`Owner` only)
- `ManageAnyAccount` — register, update, or soft-delete any member's payment account (`Owner` only)
- `ManageLoans` — create/edit/delete loans and custom loan kinds (`Owner` / `Member` only — Sprint 4)
- `ManageRecurring` — create/edit/delete recurring payments, record and reverse their payments (`Owner` / `Member` — Sprint 6, `FM-36`)
- `ManageBudget` — create the monthly budget draft, edit its envelopes, approve it (`Owner` only — Sprint 6, `FM-37`, ADR-0013)
- `ManageGoals` — create/edit/delete savings goals (`Owner` / `Member` — Sprint 6, `FM-39`)
- `ContributeToGoal` — record and reverse goal contributions (`Owner` / `Member` / `Child`; account recording rights apply on top — Sprint 6, `FM-40`)

Predefined roles have fixed capability sets (not configurable; resolved once into `FamilyActor`):
- **`Owner`**: all 10 ledger/view capabilities + `ViewFamilyWorkspace` + `ManageFamily` + `ManageAnyAccount` + `ManageLoans` *(Sprint 4)* + `ManageRecurring` + `ManageBudget` + `ManageGoals` + `ContributeToGoal` *(Sprint 6)*
- **`Member`**: all 10 ledger/view capabilities + `ViewFamilyWorkspace` + `ManageLoans` *(Sprint 4)* + `ManageRecurring` + `ManageGoals` + `ContributeToGoal` *(Sprint 6)*
- **`Child`**: `RecordOwnTransactions` + `ManageOwnAccounts` (own accounts only) + `ViewFamilyWorkspace` + `ViewGoals` + `ContributeToGoal` *(Sprint 6)*
- **`Guest`**: `ViewFamilyWorkspace` + Owner-configured subset of the 10 `GuestPermission` flags, set at invite time (stored as JSON array on `FamilyMember`; UI label `"Guest"` / `«Гость»`).
*(Composite HTTP route-entry gates such as `AnyOf([ViewAllAccounts, ManageOwnAccounts])` live in `api::auth::RouteAccessPolicy`, outside `domain`.)*

---

## 2. Payment Cards & Accounts Context

### Responsibility
Registry of all payment instruments across family members (Credit Cards, Debit Cards, Cash Envelopes, Bank Accounts) and their derived balances.
*Note: The table is `payment_accounts` and the service is `accounts_service`.*

### Aggregates & Entities
- **`PaymentAccount` (Aggregate Root)**:
  - `id: AccountId` (UUID v4)
  - `family_id: FamilyId`
  - `owner_member_id: MemberId` (immutable after creation)
  - `name: AccountName` (`1..=200` chars)
  - `kind: AccountKind` (`CreditCard`, `DebitCard`, `Cash`, `BankAccount` — immutable after creation)
  - `currency: CurrencyCode` (immutable after creation)
  - `opening_balance: SignedMoney` (immutable baseline set once at creation, defaults to `0` — never mutated on transactions)
  - `credit_limit: Option<Money>` (permitted strictly when `kind == CreditCard`)
  - `last_four: Option<LastFour>` (4 ASCII digits)
  - `bank_name: Option<BankName>` (`1..=100` chars)
  - `color: Option<HexColor>` (`#RRGGBB`)
  - `included_in_budget: bool`
  - `created_at: DateTime<Utc>`, `deleted_at: Option<DateTime<Utc>>`
- **`AccountBalanceSnapshot` (Child Entity)**:
  - `id: SnapshotId` (`AccountBalanceSnapshotId`, UUID v7)
  - `account_id: AccountId`
  - `family_id: FamilyId`
  - `year_month: YearMonth`   -- 'YYYY-MM'
  - `closing_balance: SignedMoney` -- signed decimal + `CurrencyCode` (folds in `opening_balance` on the first snapshot)
  - `computed_at: DateTime<Utc>`

*Note: Current balance for display = latest snapshot `closing_balance` + delta from active (`deleted_at IS NULL`) ledger transactions since snapshot month-end (or `opening_balance` + full active ledger sum before the first snapshot). Snapshot computation runs monthly on EventBridge Scheduler trigger (wired in Sprint 3 with `snapshot_worker`).*

---

## 3. Ledger Core Context

### Responsibility
Double-entry compatible financial movement recording and category management. Manages income, expenses, internal/cross-currency transfers, cash withdrawals, loan payment outflows, and immutable accounting amendments.

### Aggregates & Entities
- **`Transaction` (Aggregate Root)**:
  - `id: TransactionId` (UUID v7, time-sortable)
  - `family_id: FamilyId`
  - `recorded_by: MemberId`
  - `kind: TransactionKind` (`Income`, `Expense`, `Transfer`, `CashWithdrawal`, `LoanPayment`, `Reversal`)
    - *`CashWithdrawal`: Outflow from a non-cash account (`CreditCard`, `DebitCard`, `BankAccount`) into a `Cash` account (supports same-currency and cross-currency ATM withdrawals).*
    - *`LoanPayment`: Outflow from the payer account recorded when a loan payment is made, built only by `Transaction::record_loan_payment_at` from `LoanPaymentRecorded` (`idempotency_key = derive_loan_payment_idempotency_key(family_id, payment_id)` — ADR-0009 amendment 2026-12-09). Since Sprint 5 (`LD-33`) `amount` is always what left the payer account; a cross-currency payment (event `source_amount` set) carries the loan amount as `destination_amount`, and a payment on a linked loan has the card as `destination_account_id`.*
    - *`Reversal`: Negates a superseded transaction as part of `TransactionAmendment` by swapping `source_account_id` ↔ `destination_account_id` (and `amount` ↔ `destination_amount` on cross-currency rows). A `LoanPaymentReversal` writes a standalone `Reversal` of a `loan_payment` row with no corrected row (`Transaction::reverse_loan_payment_at`, Sprint 4 B6).*
  - `amount: PositiveMoney` (strictly `> 0`, in source currency — or destination currency for external `Income` / `Reversal` inflows)
  - `destination_amount: Option<PositiveMoney>` -- required iff source and destination account currencies differ on `Transfer`, `CashWithdrawal`, or their `Reversal`; forbidden when currencies match.
  - `source_account_id: Option<AccountId>`
  - `destination_account_id: Option<AccountId>`
  - `category_id: Option<CategoryId>` -- required for `Income` (`CategoryKind::Income`) and `Expense` (`CategoryKind::Expense`); optional (`CategoryKind::Transfer`) for `Transfer` and `CashWithdrawal`; `None` for `LoanPayment` and `Reversal`.
  - `tags: Vec<Tag>` (`<= 20` unique trimmed tags, `1..=40` chars each)
  - `description: Option<TransactionDescription>` (`1..=500` chars)
  - `occurred_at: DateTime<Utc>`, `created_at: DateTime<Utc>`
  - `amendment_of_id: Option<TransactionId>` -- points to the superseded original transaction
  - `idempotency_key: Uuid` (`UNIQUE (family_id, idempotency_key)`)
  - `deleted_at: Option<DateTime<Utc>>` -- set only by `DELETE /transactions/{id}` (never set on amended originals)
  - `source: Option<TransactionSource>` *(Sprint 6, `LD-48`)* -- `RecurringRecord(record_id)` or `GoalContribution(contribution_id)` for rows written from another context's record; stored as `source_type` + `source_id` (both NULL or both set). The transactions API never sets it. A row with a source is a **`SourcedTransaction`**: `amend` and `DELETE` refuse it with `CannotMutateSourcedTransaction` (`422 CANNOT_MUTATE_SOURCED_TRANSACTION`, `LD-49`) and its capability flags are `false` (`LD-50`); it changes only through its source's reverse.
  - *Recurring rows (Sprint 6 B1, `LD-34`..`LD-39`): `Transaction::record_recurring_expense_at` builds an `Expense` row from `RecurringPaymentRecorded` (description = item name at record time, dated `paid_date` 12:00 UTC, key `derive_recurring_record_idempotency_key(family_id, record_id)`), emitting `TransactionRecorded` + `RecurringPaymentLedgerized`. `Transaction::reverse_recurring_expense_at` writes a standalone `Reversal` (key `derive_recurring_record_reversal_idempotency_key`, no source, no corrected row) and emits only `RecurringPaymentReversalLedgerized`.*
- **`Category` (Aggregate Root)**:
  - `id: CategoryId` (UUID v4), `family_id: Option<FamilyId>` (`None` = read-only global system category), `name: CategoryName` (`1..=100` chars), `kind: CategoryKind` (`Income`, `Expense`, `Transfer`), `icon: Option<CategoryIcon>` (`1..=50` chars), `color: Option<HexColor>`, `deleted_at: Option<DateTime<Utc>>`

*Note on Transaction Immutability: `Transaction` has no in-place update methods (`PUT /transactions/{id}` returns `405`). Corrections use `POST /transactions/{id}/amend`, which atomically inserts a `Reversal` entry (with deterministic derived `idempotency_key`) + a corrected `Transaction` (`Reversal.id < Corrected.id`), keeping `original.deleted_at = NULL` so snapshot balance math stays exact.*

---

## 4. Debt Planner Context

### Responsibility
Active loan registry, loan payments, and repayment plan generation (Avalanche vs. Snowball, with a minimum-only baseline).
*Note: Sprint 4 covered **unlinked** loans only. Sprint 5 B1 links a `CreditCard` account to a loan (`linked_account_id`); the linked loan's balance is derived at read time from the card's ledger balance, not synced by events (ADR-0014 revision 2026-12-10, `S4-P0-2`, `LN-22..27`, `LN-57`).*

### Code layout *(Sprint 4, implemented — B0 scaffolded it; ADR-0023)*
- `domain/src/debt/`: `loan_kind.rs` (`LoanKind`), `loan.rs` (`Loan`), `loan_payment.rs` (its `LoanPayment` child, `PaymentPurpose`), `ports.rs`, `value_objects/` (`LoanName`, `LenderName`, `LoanKindName`, `AnnualInterestRate`, `LoanStatus`), `repayment/` (payoff engine: `RepaymentPlanCalculator`, `Strategy`, `MonthlyProjection`, `LoanPayoffSummary`, `PlanSummary`, `PlanResult`).
- Imports: `debt` → `shared_kernel`, `accounts`, `ledger`; `debt::repayment` → `shared_kernel` only (it returns its own `RepaymentError`; `debt/errors.rs` converts it to `DomainError`, and `RepaymentPlanCalculator::simulate` / `debt::compute_monthly_interest` keep returning `DomainError` — Sprint 6 B0); `ledger` never imports `debt` (enforced by `domain/tests/module_boundaries.rs`).
- Reused ports (not copied): `ledger::{AccountAccessReader, ExchangeRateReader, FamilyCurrencyReader}`, `accounts::AccountKind`, and `ledger::authorize_account_recording(actor: FamilyActor, account: &AccountAccess)` (`LD-12`/`LD-21`) for the payer-account check.
- Debt-owned ports in `debt::ports`: `LoanKindRepository`, `LoanRepository`, `LinkedObligationsReader` (implemented by `DsqlLinkedObligationsReader` in Sprint 6 B2), `SurplusReader` (Sprint 6 B0, shape only). Sprint 5 adds `LinkedAccountBalanceReader` (B1: card balances for many cards in one read-only transaction) and `RepaymentPlanRepository` (B2: append-only plan storage, newest per strategy). Both are implemented by `DsqlLoanRepository`.
- Debt errors and events: `debt::DebtError` and `debt::DebtEvent`, wrapped by the crate-root `DomainError::Debt` / `DomainEvent::Debt` (Sprint 6 B0, `S6-P0-4` A; until then in the root enums, `S4-P0-17`). The ledger's replies `LoanPaymentLedgerized` / `LoanPaymentReversalLedgerized` are `ledger::LedgerEvent`s.
- Service: `lambdas/debt_planner_service` (Axum HTTP API) with a second bin `debt_events` (consumes `LoanPaymentLedgerized` / `LoanPaymentReversalLedgerized`, runs the 15-minute reconciliation sweep). `ledger_service` gets a `ledger_events` bin that turns `LoanPaymentRecorded` / `LoanPaymentReversed` into ledger rows.

### Aggregates, Entities & Read Models
- **`Loan` (Aggregate Root)**:
  - `id: LoanId` (UUID v4)
  - `family_id: FamilyId`
  - `name: LoanName` (`1..=200` chars), `lender: Option<LenderName>` (`1..=200` chars)
  - `loan_kind_id: LoanKindId`
  - `principal: PositiveMoney` (immutable), `current_balance: NonNegativeMoney` (`Money<NonNegative>`, `>= 0`; `PositiveMoney` at registration, `IMP-1`; may exceed `principal`, `IMP-2`)
  - `annual_interest_rate: AnnualInterestRate` (stored as a fraction, `0 ..= 9.999999`)
  - `monthly_payment: PositiveMoney` (minimum payment)
  - `next_payment_date: NaiveDate`, `opened_date: NaiveDate` (immutable), `expected_payoff_date: Option<NaiveDate>`
  - `payment_due_day: u8` (`1..=31`) — the bank's contract day; optional input on create/update (derived from `next_payment_date.day()` when omitted), validated as `next_payment_date.day() == min(payment_due_day, last_day_of(month))` (`422 INVALID_PAYMENT_DUE_DAY`), always returned (`IMP-3`, `LN-49`)
  - `status: LoanStatus` (`Active`, `PaidOff`, `Paused`) — `Active ↔ Paused` by edit; `PaidOff` only by a payment, left only by a reversal; a `PaidOff` loan stays editable while its status stays `PaidOff` (`IMP-6`)
  - `linked_account_id: Option<AccountId>` -- the `CreditCard` account the loan is linked to (Sprint 5 B1; only loans of the system `credit_card` kind; one non-deleted loan per card). While set, `balance_source` is `linked_account`, `current_balance` is derived as `max(0, −card balance)` on reads and plans, the kind is locked, and unlink freezes the derived value (ADR-0014, `LN-22..27`, `LN-57`).
  - *`principal`, `current_balance`, `monthly_payment` share the loan currency (immutable).*
- **`LoanPayment` (Child Entity of Loan)**:
  - `id: LoanPaymentId` (UUID v7)
  - `loan_id: LoanId`
  - `family_id: FamilyId`
  - `paid_date: NaiveDate`
  - `amount: PositiveMoney`
  - `principal_portion: NonNegativeMoney`, `interest_portion: NonNegativeMoney`, `remaining_balance: NonNegativeMoney` (all `Money<NonNegative>`, `>= 0`)
  - `source_account_id: AccountId` -- payer account, same currency as the loan *(Sprint 4)*
  - `destination_account_id: Option<AccountId>` -- the linked card a payment on a linked loan goes into; its ledger row moves the money from the payer into the card (`LN-26`, `LD-33` (c)) *(Sprint 5 B1)*
  - `recorded_by: MemberId` *(Sprint 4)*
  - `purpose: PaymentPurpose` (`installment` | `extra`) -- an `installment` covers exactly one scheduled due date (`next_payment_date` advances one period on `payment_due_day`); an `extra` never moves the schedule; `paid_date` plays no role (`IMP-4`, `LN-18`) *(Sprint 4)*
  - `prev_next_payment_date: NaiveDate`, `prev_payment_due_day: u8` -- restored by a reversal *(Sprint 4)*
  - `linked_transaction_id: Option<TransactionId>` -- set after LoanPaymentLedgerized event
  - `reversed_at: Option<DateTime<Utc>>`, `reversed_by: Option<MemberId>`, `reversal_transaction_id: Option<TransactionId>` -- set by the reversal (`LoanPaymentReversed`, then `LoanPaymentReversalLedgerized`) *(Sprint 4, implemented in B6)*
  - `ledger_attempts`, `ledger_failed_at` -- sweep bookkeeping; the API exposes `ledger_status: "pending" | "ledgerized" | "failed"` (`IMP-12`, `LN-51`) *(Sprint 4)*
  - `idempotency_key: Uuid`
  - `created_at: DateTime<Utc>`
  - *Invariants: `principal_portion + interest_portion == amount`; `principal_portion <= current_balance`. Created only by `Loan::record_payment_at`, reversed only by `Loan::reverse_latest_payment_at` (latest non-reversed payment only).*
- **`LoanKind` (Dictionary Entity)**:
  - `id: LoanKindId` (UUID v4; fixed `Uuid::from_u128` values for system kinds)
  - `family_id: Option<FamilyId>` -- NULL = system-wide standard
  - `code: String` -- server-generated for family kinds (`custom_` + 12 hex chars)
  - `name: LoanKindName` (`1..=200` chars)
  - `is_system: bool`
  - *System kinds: mortgage, car_loan, personal_loan, credit_card, student_loan, medical_debt, payday_loan, heloc, business_loan, family_loan, other. Seeded by the Rust seeder in `migrate_runner`; read-only. Family kinds can be renamed and soft-deleted.*
- **`RepaymentPlan` (Read Model / Domain Service Output)**:
  - Output of `RepaymentPlanCalculator` (`debt::repayment`). Sprint 4 computed it on demand without storing it. **Sprint 5 B2 stores every generation** as `debt::RepaymentPlan` (`PlanId`, UUID v7; `debt::repayment_plan`) through `RepaymentPlanRepository`, with a `PortfolioHash` over the non-derived inputs (`LN-53`); `GET /loans/repayment-plan?strategy=` returns the newest one with `is_stale` (`LN-54`). An `Active` linked loan with no card debt is left out of the simulation.
  - Input (`RepaymentPlanInput` / `POST /loans/repayment-plan/generate`): `strategy: Strategy` (`avalanche`, `snowball`), `extra_budget: NonNegativeMoney` (`>= 0`, in the family `home_currency` = `plan_currency`). Loans in other currencies are converted with the latest stored rate, rounded half-even to 2 dp with a `0.01` floor for any non-zero amount (`IMP-10`, `LN-45`).
  - Output (`PlanResult` / `RepaymentPlanResponse`): `strategy`, `plan_currency: CurrencyCode`, `summary` and `baseline: PlanSummary` (`months: u32`, `total_interest: NonNegativeMoney`, `payoff_month: YearMonth | null`), `interest_saved: SignedMoney` (`baseline.total_interest − summary.total_interest`), `months_saved: i32`, `loan_summaries: Vec<LoanPayoffSummary>` (per loan: `payoff_month: YearMonth | null`, `payoff_month_index`, `total_interest`, `total_paid`, `remaining_balance`, `has_negative_amortization: bool`), `projections: Vec<MonthlyProjection>` (per month and loan: `starting_balance`, `interest`, `principal: SignedMoney` — negative when the payment is below the interest —, `payment`, `ending_balance`), `excluded_loans` (non-active loans with their `PlanLoanStatus`: `paused`, `paid_off`, `deleted`; `LN-40`).
  - A plan in which nothing pays off within the 600-month horizon is still `200`: unpaid loans have `payoff_month: null` and `has_negative_amortization` where it applies; there is no `PLAN_HORIZON_EXCEEDED` (`IMP-15`).
  - *Superseded field names (pre-Sprint 4 sketch): `RepaymentStrategy` → `Strategy`, `extra_monthly_budget` → `extra_budget`, `projection` → `projections`, `estimated_payoff_date: NaiveDate` → `summary.payoff_month: Option<YearMonth>`, `total_interest_saved: NonNegativeMoney` → `interest_saved: SignedMoney`.*

---

## 5. Recurring Payments Context

### Responsibility
Registry of all committed obligations (utilities, subscriptions, insurance, rent) that recur on a fixed or predictable schedule.

### Aggregates *(Sprint 6 B1, implemented; spec `backend/specs/domain/recurring-payments.md`)*
- **`RecurringPayment` (Aggregate Root)**:
  - `id: RecurringPaymentId` (UUID v4)
  - `family_id: FamilyId`
  - `name: RecurringName` (trimmed, `1..=200` chars), `kind: RecurringKind` (`Utility`, `Subscription`, `Insurance`, `Rent`, `Other`)
  - `amount: PositiveMoney` (the planned amount; its currency is fixed at creation), `is_variable_amount: bool` (informational)
  - `schedule: Schedule` = `frequency: PaymentFrequency` (`Monthly`, `Quarterly`, `Annual`, `Irregular`) + `frequency_config: Option<FrequencyConfig>` — `{ due_day: 1..=28 | "last", anchor_month: 1..=12 }`, anchor only for `Quarterly` / `Annual`; `Irregular` has no config (`RC-06`)
  - `payment_account_id: AccountId` (required; an active account of the family in the item currency, `RC-04`)
  - `category_id: CategoryId` (required; a visible, active `Expense` category, `RC-05`)
  - `next_due_date: Option<NaiveDate>` — the earliest due date from today on create, on a schedule change and on reactivation (`RC-07`, `RC-11`); each record advances it one period from the stored date (`RC-08`, `RC-22`); `None` for `Irregular`
  - `linked_loan_id: Option<LoanId>` (insurance only, same family, live/not paid-off, same currency, `RC-17..20`)
  - `notes: Option<RecurringNotes>` (`1..=1000` chars; blank = none)
  - `is_active: bool`, `created_at`, `deleted_at: Option<DateTime<Utc>>` (soft delete; a deleted item is "not found" everywhere)
- **`RecurringPaymentRecord`** (child entity, UUID v7): one actual payment — `actual_amount: PositiveMoney` (free, in the item currency), `paid_date` (from the item's creation date to tomorrow UTC, `RC-24`), `payment_account_id`, `category_id`, `recorded_by`, `prev_next_due_date` (restored on reversal), `idempotency_key` (in the request body, ADR-0025), `linked_transaction_id`, `reversed_at` / `reversed_by` / `reversal_transaction_id`, and the ledger bookkeeping `ledger_attempts`, `last_republished_at`, `ledger_failed_at` → `ledger_status` (`pending` / `ledgerized` / `failed`). Only the latest non-reversed record can be reversed (`RC-29`).
- **`MonthlyShare`** (read value): `amount` for `Monthly`, `/3` for `Quarterly`, `/12` for `Annual`, `0` for `Irregular`, rounded half-even to 2 places per item (`RC-09`).

*Record choreography (as loan payments, ADR-0009):* `POST /recurring/{id}/records` commits the record and emits `RecurringPaymentRecorded` → `ledger_events` writes the `expense` row (`LD-34`) and emits `RecurringPaymentLedgerized` → the `recurring_events` consumer stores `linked_transaction_id` (`RC-33`). A reverse emits `RecurringPaymentRecordReversed` → `ledger_events` writes the `Reversal` → `RecurringPaymentReversalLedgerized` → `recurring_events` stores `reversal_transaction_id`. A 15-minute sweep in `recurring_events` republishes pending events and marks a record `failed` after `MAX_LEDGER_ATTEMPTS = 8` (`RC-34`).

*Authorization:* read needs `ViewRecurring`; register / update / delete need `ManageRecurring`; record and reverse need `ManageRecurring` **and** the ledger right to record on the item's account (`RC-32`).

*Notes:*
- *A `RecurringPayment(insurance)` with `linked_loan_id` set is called a `LoanBoundInsurance`. The `DebtServiceCost` for a loan = `monthly_payment + Σ monthly_share(active non-deleted linked insurance)` (`RC-21`, `LN-58..62`), read in one batch query per family via `DsqlLinkedObligationsReader`. Linked insurance is never applied to the loan principal in the payoff engine (`LN-59`).*
- *When `LoanPaidOff` event fires, `notification_service` sends Owner a reminder to review linked insurance payments.*

---

## 6. Budget & Limits Context

### Responsibility
Monthly spending envelopes in the family's home currency (`ADR-0013`, `specs/api/budget-approval.md`). Idempotent Owner-triggered draft creation (`POST /budget/{year}/{month}`, shared with the Sprint 7 1st-of-month scheduler) seeds committed envelopes from active scheduled recurring payments and copies discretionary envelopes and expected income from the previous month.

### Aggregates & Entities
- **`MonthlyBudget` (Aggregate Root, UUID v4)**:
  - `id: BudgetId`, `family_id: FamilyId`, `year_month: YearMonth` (unique per family)
  - `status: BudgetStatus` (`Draft`, `Active`; no reopen)
  - `total_income_expected: NonNegativeMoney` (home currency)
  - `envelopes: Vec<BudgetEnvelope>` (totals `total_committed`, `total_discretionary_limit`, `total_spent`, `loan_payments`, and `true_disposable_surplus` are computed on read, not stored)
  - `created_at: DateTime<Utc>`, `created_by: MemberId`
  - `approved_by: Option<MemberId>`, `approved_at: Option<DateTime<Utc>>`
- **`BudgetEnvelope` (Child Entity, UUID v4)**:
  - `id: BudgetEnvelopeId`, `budget_id: BudgetId`, `category_id: CategoryId` (visible active `Expense` category; unique per budget)
  - `kind: EnvelopeKind` (`committed` / `discretionary`)
  - `limit_amount: NonNegativeMoney` (home currency, `>= 0`), `order_index: i16` (`>= 0`, ties ordered by category name), `alert_threshold_percent: i16` (`1..=100`, default `80`)
  - *Note: `spent`, `loan_payments`, `alert_reached`, and `true_disposable_surplus` are evaluated on read (`evaluate_budget`, Sprint 6 B4): `spent` sums non-reversed `expense` ledger rows in UTC month boundaries converted at each transaction date's FX rate (flagging `spent_incomplete` / `missing_pairs` instead of failing); `loan_payments` tracks `Active` + `Paused` loan minimums (`amount`) at the read-day FX rate and non-reversed `loan_payment` rows (`spent`) at each row date's FX rate; `true_disposable_surplus` (TDS) is signed home currency or `null` with `surplus_missing_pairs` when a rate is missing on read.*

*Lifecycle Flow Note (`BG-01..06`, `BG-16..38`):*
1. Owner calls `POST /budget/{year}/{month}` (idempotent per month; Sprint 7 scheduler calls the same `seed_draft` domain service) → seeds committed envelopes per category of active scheduled recurring payments (converted half-even at seeding-day FX rate), copies discretionary envelopes and expected income from the previous month (`draft` or `active`; committed wins on category overlap), and emits `BudgetDraftCreated`.
2. Owner replaces the envelope set and expected income in `Draft` via `PUT /budget/{year}/{month}/envelopes` (`ManageBudget`; may edit both committed and discretionary envelopes, `BG-39`).
3. Owner approves via `POST /budget/{year}/{month}/approve` → transitions to `Active`, locks envelopes (`409 BUDGET_ALREADY_ACTIVE` on further edits or approvals), and emits `BudgetApproved`.

---

## 7. Future Planning Context

### Responsibility
Goal-based savings tracking, contribution ledger choreography (`source_account_id` + `linked_account_id` -> `transfer`), linear pace calculation, and required monthly savings projection (`SG-01..36`, Sprint 6 B5).

### Aggregates & Entities
- **`SavingsGoal` (Aggregate Root, `domain::planning`)**:
  - `id: GoalId` (UUID v4), `family_id: FamilyId`, `name: GoalName` (`1..=200` chars)
  - `target_amount: PositiveMoney` (fixed goal currency at creation), `target_date: Option<NaiveDate>`
  - `linked_account_id: Option<AccountId>` (must be same currency, optional), `color: Option<HexColor>`, `icon: Option<GoalIcon>`
  - `status: GoalStatus` (`InProgress`, `Achieved`, `Cancelled` — stored; `Achieved` <=> `current_saved >= target_amount` for non-cancelled goals; `Cancelled` is terminal)
  - `created_at: DateTime<Utc>`, `deleted_at: Option<DateTime<Utc>>`
  - *Computed on read (`GoalProgress`)*: `current_saved` (`SUM(non-reversed GoalContribution.amount)`), `progress_percent` (2 dp half-even, uncapped), `pace: Option<GoalPace>` (`OnTrack`, `Behind`, `NoTargetDate`, `Achieved`; `None` when cancelled), `required_monthly_contribution: Option<NonNegativeMoney>`
- **`GoalContribution` (Child Entity of SavingsGoal)**:
  - `id: GoalContributionId` (UUID v7), `goal_id: GoalId`, `family_id: FamilyId`
  - `amount: PositiveMoney`, `contributed_date: NaiveDate` (`goal.created_at.date_naive()..=today+1d`)
  - `source_account_id: Option<AccountId>`, `destination_account_id: Option<AccountId>` (snapshot of `goal.linked_account_id` at record time)
  - `recorded_by: MemberId`, `note: Option<ContributionNote>`, `idempotency_key: Uuid`, `created_at: DateTime<Utc>`
  - Reversal & ledger sync: `reversed_at`, `reversed_by`, `linked_transaction_id`, `reversal_transaction_id`, `ledger_attempts`, `ledger_failed_at`; derived `ledger_status` (`not_applicable` | `pending` | `ledgerized` | `failed`)
  - When both `source_account_id` and `destination_account_id` are set, `GoalContributionRecorded` / `GoalContributionReversed` are ledgerized as `SourcedTransaction` `transfer` / `Reversal` rows by `ledger_events` and linked back by `planning_events` (`SG-35`, `SG-36`, `LD-40..47`).

---

## 8. Notifications Context

### Responsibility
Event-driven delivery of payment reminders, budget alerts, and overdue notices via Web Push and FCM.

---

## 9. Currency & Exchange Rates Context

### Responsibility
Fetches and stores official daily exchange rates and answers "the rate for this pair on this day" for multi-currency balance display, repayment plans and True Disposable Surplus calculation. Module `domain::fx` (imports `shared_kernel` only, ADR-0023 amendment 2026-12-10); spec [`exchange-rates.md`](../../backend/specs/domain/exchange-rates.md) `FX-01..07`.

### Entities
- **ExchangeRate** (no lifecycle, insert-only, one per `(provider, base_currency, quote_currency, rate_date)`):
  - `provider: RateProvider`         (`Bnm` / `Ecb`)
  - `base_currency: CurrencyCode`   (e.g. MDL)
  - `quote_currency: CurrencyCode`  (foreign currency)
  - `rate: Decimal`                  (1 quote = rate base; `> 0`, ≤ 8 dp)
  - `rate_date: NaiveDate`           (official date; `fetched_at` is stored but never used for selection)
- **Rate lookup** `lookup_rate(rows, base, quote, on_date) -> Option<LookedUpRate { rate, rate_date, provider, is_derived }>`: direct → inverse → cross via MDL (`FX-04`).

### Ports
- `fx::ExchangeRateRepository` — `store_all` (insert-only, returns the inserted count) and `find_candidates(base, quote, on_date)` (rows the lookup needs).
- `ledger::ExchangeRateReader::find_rate(base, quote, on_date) -> Option<DatedRate { rate, rate_date }>` — the lookup result as the Ledger and Debt Planner consume it. Both are implemented by `infrastructure::repositories::DsqlExchangeRateRepository`.

### Infrastructure Service
- `exchange_rate_fetcher` Lambda — runs daily via EventBridge Scheduler (`cron(30 16 * * ? *)` UTC), DLQ + alarms
- Providers: `ExchangeRateProvider` trait in `infrastructure::exchange_rates` (ADR-0016); **both** run on every fetch, each for its own pairs:
  - `BnmProvider` (National Bank of Moldova) — CSV, `base = MDL`
  - `FrankfurterProvider` (ECB) — JSON, `quote = EUR`
- A failed provider emits the `FailedRateFetches` metric and fails the run; the other provider's rows are kept. No domain event is emitted (readers query by date).
- Read API: `GET /exchange-rates` in `ledger_service` (`FX-07`).
