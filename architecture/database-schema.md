# Database Schema Specification — Aurora DSQL

All tables and indexes conform to Aurora DSQL constraints:
- **Primary Key Strategy**: UUID v7 (`Uuid::now_v7()`) for high-throughput time-series and append logs; UUID v4 (`Uuid::new_v4()`) for security tokens and low-frequency aggregate roots. See [Aurora DSQL PK Guide](aurora-dsql.md#4-primary-key-strategy-uuid-v4-vs-uuid-v7-rfc-9562).
- **PK Generation & Version Enforcement**: Primary keys have **no SQL `DEFAULT`** — the application's typed IDs (`domain::shared_kernel::ids`) are the only generator. Each PK carries a named CHECK `<table>_id_uuid_v4` / `<table>_id_uuid_v7`: `CHECK (substr(id::text, 15, 1) = '<4|7>' AND substr(id::text, 20, 1) IN ('8','9','a','b'))` (RFC 9562 version nibble + variant; equivalent to `uuid_extract_version(id) = <4|7>`, which PostgreSQL 16 lacks). The blocks below abbreviate it as a comment.
- **Referential Integrity**: Explicit DB Foreign Keys (`REFERENCES`) ensuring integrity across bounded contexts.
- **Semi-Structured Attributes**: Native `JSONB` data types for structured document storage (`permissions`, `frequency_config`, `projection`, `tags`).
- **Deletions**: Soft-deletes (`deleted_at TIMESTAMPTZ NULL`) with `ON DELETE RESTRICT` semantics.
- **Index Management**: Asynchronous index creation (`CREATE INDEX ASYNC`).
- **Migration Format**: Single DDL statement per migration file. *(SQL blocks below show canonical table/index definitions for readability; executable migration files in `backend/migrations/*.sql` prepend `-- no-transaction` on line 1 and use `IF NOT EXISTS`, enforced by `infrastructure/tests/migration_invariants.rs`.)*

---

## 1. Table Definitions (18 Tables)

### 1.1 Identity & Family Context

#### `family_families`
```sql
CREATE TABLE family_families (
  id              UUID PRIMARY KEY,  -- CHECK family_families_id_uuid_v4
  name            VARCHAR(200)  NOT NULL,
  home_currency   CHAR(3)       NOT NULL DEFAULT 'USD',
  created_at      TIMESTAMPTZ   NOT NULL DEFAULT now(),
  deleted_at      TIMESTAMPTZ
);
```

#### `family_members`
```sql
CREATE TABLE family_members (
  id              UUID PRIMARY KEY,  -- CHECK family_members_id_uuid_v4
  family_id       UUID          NOT NULL REFERENCES family_families(id),
  user_id         UUID          NOT NULL,        -- Cognito sub
  display_name    VARCHAR(100)  NOT NULL,
  role            VARCHAR(10)   NOT NULL CONSTRAINT family_members_role_check CHECK (role IN ('owner','member','child','guest')),
  permissions     JSONB         NOT NULL DEFAULT '[]'::jsonb,  -- JSON array of Permission flags (used when role = 'guest')
  relationship    VARCHAR(50),                    -- e.g. 'Grandma', 'Cousin'
  joined_at       TIMESTAMPTZ   NOT NULL DEFAULT now(),
  deleted_at      TIMESTAMPTZ,
  UNIQUE (family_id, user_id),
  UNIQUE (family_id, id)
);
```

#### `family_invite_tokens`
```sql
CREATE TABLE family_invite_tokens (
  id              UUID          PRIMARY KEY,  -- CHECK family_invite_tokens_id_uuid_v4
  token_hash      CHAR(64)      NOT NULL UNIQUE,
  family_id       UUID          NOT NULL REFERENCES family_families(id),
  role            VARCHAR(10)   NOT NULL CONSTRAINT family_invite_tokens_role_check CHECK (role IN ('member','child','guest')),
  permissions     JSONB         NOT NULL DEFAULT '[]'::jsonb,  -- JSON array of Permission flags for Role::Guest invites
  relationship    VARCHAR(50),
  created_by      UUID          NOT NULL,
  created_at      TIMESTAMPTZ   NOT NULL DEFAULT now(),
  expires_at      TIMESTAMPTZ   NOT NULL,
  used            BOOLEAN       NOT NULL DEFAULT false,
  FOREIGN KEY (family_id, created_by) REFERENCES family_members(family_id, id)
);
```

---

### 1.2 Payment Cards & Accounts Context

#### `payment_accounts`
```sql
CREATE TABLE payment_accounts (
  id                  UUID PRIMARY KEY,  -- CHECK payment_accounts_id_uuid_v4
  family_id           UUID          NOT NULL REFERENCES family_families(id),
  owner_member_id     UUID          NOT NULL,
  name                VARCHAR(200)  NOT NULL,
  kind                VARCHAR(20)   NOT NULL CHECK (kind IN ('credit_card','debit_card','cash','bank_account')),
  currency            CHAR(3)       NOT NULL,
  opening_balance     NUMERIC(19,4) NOT NULL DEFAULT 0, -- immutable initial balance
  credit_limit        NUMERIC(19,4),             -- CreditCard only
  last_four           VARCHAR(4),
  bank_name           VARCHAR(100),
  color               VARCHAR(7),
  included_in_budget  BOOLEAN       NOT NULL DEFAULT true,
  created_at          TIMESTAMPTZ   NOT NULL DEFAULT now(),
  deleted_at          TIMESTAMPTZ,
  UNIQUE (family_id, id),
  FOREIGN KEY (family_id, owner_member_id) REFERENCES family_members(family_id, id)
);
```

#### `account_balance_snapshots`
```sql
CREATE TABLE account_balance_snapshots (
  id              UUID PRIMARY KEY,  -- CHECK account_balance_snapshots_id_uuid_v7
  account_id      UUID          NOT NULL,
  family_id       UUID          NOT NULL REFERENCES family_families(id),
  year_month      CHAR(7)       NOT NULL,  -- 'YYYY-MM', e.g. '2026-03'
  closing_balance NUMERIC(19,4) NOT NULL,
  currency        CHAR(3)       NOT NULL,
  as_of           TIMESTAMPTZ   NOT NULL,  -- watermark (ADR-0006 rev. 2026-12-02)
  computed_at     TIMESTAMPTZ   NOT NULL DEFAULT now(),
  UNIQUE (account_id, year_month),
  FOREIGN KEY (family_id, account_id) REFERENCES payment_accounts(family_id, id)
);
```

---

### 1.3 Ledger Core Context

#### `ledger_categories`
```sql
CREATE TABLE ledger_categories (
  id          UUID PRIMARY KEY,  -- CHECK ledger_categories_id_uuid_v4
  family_id   UUID REFERENCES family_families(id), -- NULL = system default
  name        VARCHAR(100) NOT NULL,
  kind        VARCHAR(10)  NOT NULL CHECK (kind IN ('income','expense','transfer')),
  icon        VARCHAR(50),
  color       VARCHAR(7),
  deleted_at  TIMESTAMPTZ
);
```

#### `ledger_transactions`
```sql
CREATE TABLE ledger_transactions (
  id                          UUID PRIMARY KEY,  -- CHECK ledger_transactions_id_uuid_v7
  family_id                   UUID          NOT NULL REFERENCES family_families(id),
  recorded_by                 UUID          NOT NULL,
  kind                        VARCHAR(20)   NOT NULL CHECK (kind IN ('income','expense','transfer','cash_withdrawal','loan_payment','reversal')),
  amount_value                NUMERIC(19,4) NOT NULL,
  amount_currency             CHAR(3)       NOT NULL,
  source_account_id           UUID,                                       -- NULL for external income
  destination_account_id      UUID,                                       -- NULL for external expense
  destination_amount_value    NUMERIC(19,4),                              -- cross-currency transfer / loan_payment (LD-33)
  destination_amount_currency CHAR(3),                                    -- cross-currency transfer / loan_payment (LD-33)
  category_id                 UUID REFERENCES ledger_categories(id),
  amendment_of_id             UUID,                                       -- NULL for original entries; points to corrected tx
  tags                        JSONB         NOT NULL DEFAULT '[]'::jsonb, -- JSON array of tags
  description                 TEXT,
  occurred_at                 TIMESTAMPTZ   NOT NULL,
  created_at                  TIMESTAMPTZ   NOT NULL DEFAULT now(),
  idempotency_key             UUID          NOT NULL,
  deleted_at                  TIMESTAMPTZ,
  source_type                 VARCHAR(20)   CHECK (source_type IN ('recurring_record','goal_contribution')), -- Sprint 6 (B0): row created from another context's record (LD-48)
  source_id                   UUID,                                       -- Sprint 6 (B0): RecurringPaymentRecordId or GoalContributionId
  CONSTRAINT ledger_transactions_source_pair
    CHECK ((source_type IS NULL) = (source_id IS NULL)),                  -- Sprint 6 (B0)
  UNIQUE (family_id, id),
  UNIQUE (family_id, idempotency_key),
  FOREIGN KEY (family_id, recorded_by) REFERENCES family_members(family_id, id),
  FOREIGN KEY (family_id, source_account_id) REFERENCES payment_accounts(family_id, id),
  FOREIGN KEY (family_id, destination_account_id) REFERENCES payment_accounts(family_id, id),
  FOREIGN KEY (family_id, amendment_of_id) REFERENCES ledger_transactions(family_id, id)
);
```

*Sprint 6 (`B0`, 2026-12-14, `IMP-0`)*: `source_type` / `source_id` and their pair CHECK were added **in place** to `20260616000007_create_ledger_transactions.sql`. No code writes them yet; from B1 the ledger sets them on rows it creates from a recurring payment record or a goal contribution (`LD-48`).

---

### 1.4 Debt Planner Context

#### `debt_loan_kinds`
```sql
CREATE TABLE debt_loan_kinds (
  id          UUID PRIMARY KEY,  -- CHECK debt_loan_kinds_id_uuid_v4
  family_id   UUID REFERENCES family_families(id), -- NULL = system-wide standard kind
  code        VARCHAR(50)  NOT NULL,
  name        VARCHAR(200) NOT NULL,
  is_system   BOOLEAN      NOT NULL DEFAULT false,
  sort_order  SMALLINT     NOT NULL DEFAULT 0,
  deleted_at  TIMESTAMPTZ,
  UNIQUE (family_id, code)
  -- Note on DSQL: Standard SQL UNIQUE permits multiple NULL values for family_id.
  -- System seed deduplication is verified via Sprint 4 integration tests.
);
```

*Sprint 4 (`B0` — ADR-0007 rev. 2026-12-04)*: system kinds (`family_id IS NULL`, `is_system = true`) are **not** inserted by a migration (migrations stay DDL-only). The idempotent Rust seeder in `infrastructure/src/db/seed.rs`, run by `migrate_runner`, inserts them with deterministic RFC 9562 v4 UUIDs (`Uuid::from_u128` constants validated via `LoanKindId::try_from_uuid`) and `ON CONFLICT (id) DO NOTHING`, the same mechanism as the system `ledger_categories`. Family kind `code` is server-generated (`custom_` + 12 hex chars).

#### `debt_loans`
```sql
CREATE TABLE debt_loans (
  id                    UUID PRIMARY KEY,  -- CHECK debt_loans_id_uuid_v4
  family_id             UUID          NOT NULL REFERENCES family_families(id),
  name                  VARCHAR(200)  NOT NULL,
  lender                VARCHAR(200),
  loan_kind_id          UUID          NOT NULL REFERENCES debt_loan_kinds(id),
  linked_account_id     UUID,
  principal_value       NUMERIC(19,4) NOT NULL,
  principal_currency    CHAR(3)       NOT NULL,
  balance_value         NUMERIC(19,4) NOT NULL,
  balance_currency      CHAR(3)       NOT NULL,
  annual_interest_rate  NUMERIC(8,6)  NOT NULL, -- FRACTION, not percent: 0.2499 = 24.99 %, max 9.999999 (Sprint 4 semantics, ADR-0008 rev.)
  monthly_payment_value NUMERIC(19,4) NOT NULL,
  monthly_payment_curr  CHAR(3)       NOT NULL,
  next_payment_date     DATE          NOT NULL,
  payment_due_day       SMALLINT      NOT NULL CHECK (payment_due_day BETWEEN 1 AND 31),
  opened_date             DATE          NOT NULL,
  expected_payoff_date  DATE,
  status                VARCHAR(20)   NOT NULL DEFAULT 'active' CHECK (status IN ('active','paid_off','paused')),
  created_at            TIMESTAMPTZ   NOT NULL DEFAULT now(),
  deleted_at            TIMESTAMPTZ,
  CONSTRAINT debt_loans_same_currency
    CHECK (principal_currency = balance_currency AND balance_currency = monthly_payment_curr),
  UNIQUE (family_id, id),
  FOREIGN KEY (family_id, linked_account_id) REFERENCES payment_accounts(family_id, id)
);
```

#### `debt_loan_payments`
```sql
CREATE TABLE debt_loan_payments (
  id                    UUID PRIMARY KEY,  -- CHECK debt_loan_payments_id_uuid_v7
  loan_id               UUID          NOT NULL,
  family_id             UUID          NOT NULL REFERENCES family_families(id),
  paid_date               DATE          NOT NULL,
  amount_value          NUMERIC(19,4) NOT NULL,
  amount_currency       CHAR(3)       NOT NULL,
  principal_portion     NUMERIC(19,4) NOT NULL,
  interest_portion      NUMERIC(19,4) NOT NULL,
  remaining_balance     NUMERIC(19,4) NOT NULL,
  linked_transaction_id UUID,
  created_at            TIMESTAMPTZ   NOT NULL DEFAULT now(),
  idempotency_key       UUID          NOT NULL,
  source_account_id       UUID        NOT NULL, -- Sprint 4 (B0): payer account
  source_amount_value     NUMERIC(19,4),        -- Sprint 5 (B0; written since B4): cross-currency payment, amount in the payer's currency (LN-55)
  source_amount_currency  CHAR(3),              -- Sprint 5 (B0): set together with source_amount_value
  destination_account_id  UUID,                 -- Sprint 5 (B0): linked credit card (ADR-0014 rev. 2026-12-10, LN-26)
  recorded_by             UUID        NOT NULL, -- Sprint 4 (B0): member who recorded the payment
  purpose                 VARCHAR(16) NOT NULL CHECK (purpose IN ('installment','extra')), -- IMP-3 (LN-18)
  prev_next_payment_date  DATE        NOT NULL, -- Sprint 4 (B0): restored by a reversal
  prev_payment_due_day    SMALLINT    NOT NULL CHECK (prev_payment_due_day BETWEEN 1 AND 31), -- IMP-4 (LN-28)
  reversed_at             TIMESTAMPTZ,          -- Sprint 4 (B0/B6): set by a reversal
  reversed_by             UUID,                 -- Sprint 4 (B0/B6)
  reversal_transaction_id UUID,                 -- Sprint 4 (B0/B6): set when the ledger Reversal row exists
  ledger_attempts         SMALLINT    NOT NULL DEFAULT 0 CHECK (ledger_attempts >= 0), -- IMP-12 (LN-51)
  last_republished_at     TIMESTAMPTZ,          -- IMP-12 (LN-51): sweep fairness order
  ledger_failed_at        TIMESTAMPTZ,          -- IMP-12 (LN-51): set after 8 republishes
  CONSTRAINT debt_loan_payments_source_amount_pair
    CHECK ((source_amount_value IS NULL) = (source_amount_currency IS NULL)), -- Sprint 5 (B0)
  UNIQUE (family_id, idempotency_key),
  FOREIGN KEY (family_id, loan_id) REFERENCES debt_loans(family_id, id),
  FOREIGN KEY (family_id, linked_transaction_id) REFERENCES ledger_transactions(family_id, id),
  FOREIGN KEY (family_id, source_account_id) REFERENCES payment_accounts(family_id, id),         -- Sprint 4 (B0)
  FOREIGN KEY (family_id, destination_account_id) REFERENCES payment_accounts(family_id, id),    -- Sprint 5 (B0)
  FOREIGN KEY (family_id, recorded_by) REFERENCES family_members(family_id, id),                 -- Sprint 4 (B0)
  FOREIGN KEY (family_id, reversed_by) REFERENCES family_members(family_id, id),                 -- Sprint 4 (B0)
  FOREIGN KEY (family_id, reversal_transaction_id) REFERENCES ledger_transactions(family_id, id) -- Sprint 4 (B0)
);
```

*Sprint 4 (`B0` — `S4-P0-15` = B)*: the six marked columns and four FKs live **in the original** `20260616000010_create_debt_loan_payments.sql` (and `20260616000027_idx_loan_payments.sql` indexes `(family_id, loan_id, paid_date, id)` for tenant-qualified keyset pagination), keeping the base table schema at 18 tables plus two async reconciliation-sweep indexes added in `B9` (`20261209000001`–`20261209000002`, total **44** migrations / **26** async indexes). `NOT NULL` works because the table is created fresh on a reset/empty cluster ([`aws-deployment-and-teardown.md` §4.4](../deployment/aws-deployment-and-teardown.md#44-upgrading-an-existing-sprint-23-environment-to-sprint-4)).

*Implementation decisions (2026-12-09, `IMP-0`)*: `purpose`, `prev_payment_due_day` and the ledger sync bookkeeping (`ledger_attempts`, `last_republished_at`, `ledger_failed_at`) were also added **in place** to the same migration (dev schema re-created; still **44** migrations / **26** async indexes). The bookkeeping is persistence-only: the reconciliation sweep increments `ledger_attempts` and stamps `last_republished_at` on each republish, sets `ledger_failed_at` instead after `8` attempts, and a successful link (`linked_transaction_id` or `reversal_transaction_id`) resets all three (`LN-51`). `ledger_status` on the API is `"failed"` if `ledger_failed_at` is set, else `"ledgerized"` if `linked_transaction_id` is set, else `"pending"`.

*Sprint 5 (`B0`, 2026-12-10, `IMP-0`)*: `source_amount_value` / `source_amount_currency` (cross-currency payments, `LN-55`), `destination_account_id` (payments on a linked credit card, ADR-0014 revision 2026-12-10) and their FK and pair CHECK were added **in place** to the same migration; `paid_at` became `paid_date` (ADR-0025 D3). With the `debt_repayment_plans`, `exchange_rates`, `budget_envelopes` and `goal_contributions` changes below and two new async indexes (`20261210000001`–`20261210000002`) the total is **46** migrations / **28** async indexes. The dev schema must be re-created ([`aws-deployment-and-teardown.md` §4.4B](../deployment/aws-deployment-and-teardown.md#44b-upgrading-a-sprint-4-environment-to-sprint-5)).

#### `debt_repayment_plans`
```sql
CREATE TABLE debt_repayment_plans (
  id                    UUID PRIMARY KEY,  -- CHECK debt_repayment_plans_id_uuid_v7
  family_id             UUID          NOT NULL REFERENCES family_families(id),
  strategy              VARCHAR(20)   NOT NULL CHECK (strategy IN ('avalanche','snowball')),
  extra_budget_value    NUMERIC(19,4) NOT NULL,
  extra_budget_currency CHAR(3)       NOT NULL,
  extra_budget_source   VARCHAR(16)   NOT NULL DEFAULT 'request'
    CHECK (extra_budget_source IN ('request','budget_active','budget_draft')),  -- Sprint 6 (B0): where extra_budget came from (LN-63)
  plan_currency         CHAR(3)       NOT NULL,  -- Sprint 5 (B0): family home currency at generation time
  portfolio_hash        CHAR(64)      NOT NULL,  -- Sprint 5 (B0): SHA-256 hex over the plan inputs (LN-53)
  generated_at          TIMESTAMPTZ   NOT NULL DEFAULT now(),
  estimated_payoff_date DATE,                    -- Sprint 5 (B0): was estimated_payoff (ADR-0025 D3)
  interest_saved_value  NUMERIC(19,4),
  projection            JSONB         NOT NULL,  -- JSON serialized PlanResult (whole engine output; Sprint 5 B2)
  UNIQUE (family_id, id)
);
```

*Unused in Sprint 4*: repayment plans were computed on demand by `POST /loans/repayment-plan/generate` and not stored (`S4-P0-13` B). Sprint 5 B2 stores one row per call (`LN-52`); `is_stale` is computed on read by comparing `portfolio_hash` with the current portfolio (`LN-53`), so it is not a column. `projection` holds the whole serialized `PlanResult` (summary, baseline, per-loan summaries, monthly projections, excluded loans, and since B3 the `exchange_rates` used with their `rate_date`; older rows without that key read as an empty list); the migration's inline comment (`Vec<MonthlyProjection>`) predates B2 and is left as is, because editing an applied migration changes its checksum. `estimated_payoff_date` is the last day of the strategy's payoff month (`NULL` past the 600-month horizon) and `interest_saved_value` copies `interest_saved`.

*Sprint 6 (`B0`, 2026-12-14, `IMP-0`)*: `extra_budget_source` was added **in place**; no code writes it yet, so every row takes the default `'request'` until B4 derives `extra_budget` from the budget (`LN-63`).

---

### 1.5 Recurring Payments Context

#### `recurring_payments`
```sql
CREATE TABLE recurring_payments (
  id                   UUID PRIMARY KEY,  -- CHECK recurring_payments_id_uuid_v4
  family_id            UUID          NOT NULL REFERENCES family_families(id),
  name                 VARCHAR(200)  NOT NULL,
  kind                 VARCHAR(20)   NOT NULL CHECK (kind IN ('utility','subscription','insurance','rent','other')),
  amount_value         NUMERIC(19,4) NOT NULL,
  amount_currency      CHAR(3)       NOT NULL,
  is_variable_amount   BOOLEAN       NOT NULL DEFAULT false,
  frequency            VARCHAR(20)   NOT NULL CHECK (frequency IN ('monthly','quarterly','annual','irregular')),
  frequency_config     JSONB         NOT NULL DEFAULT '{}'::jsonb,  -- {"due_day": 1..28 | "last", "anchor_month"?: 1..12}; '{}' for irregular (S6-P0-6)
  payment_account_id   UUID          NOT NULL,                       -- Sprint 6 (B0): recording needs an account (RC Q1)
  category_id          UUID          NOT NULL REFERENCES ledger_categories(id),
  linked_loan_id       UUID,
  next_due_date        DATE,
  is_active            BOOLEAN       NOT NULL DEFAULT true,
  notes                TEXT,
  created_at           TIMESTAMPTZ   NOT NULL DEFAULT now(),
  deleted_at           TIMESTAMPTZ,
  UNIQUE (family_id, id),
  FOREIGN KEY (family_id, payment_account_id) REFERENCES payment_accounts(family_id, id),
  FOREIGN KEY (family_id, linked_loan_id) REFERENCES debt_loans(family_id, id)
);
```

#### `recurring_payment_records`
```sql
CREATE TABLE recurring_payment_records (
  id                      UUID PRIMARY KEY,  -- CHECK recurring_payment_records_id_uuid_v7
  recurring_payment_id    UUID          NOT NULL,
  family_id               UUID          NOT NULL REFERENCES family_families(id),
  actual_amount_value     NUMERIC(19,4) NOT NULL,
  actual_amount_currency  CHAR(3)       NOT NULL,
  paid_date               DATE          NOT NULL,
  payment_account_id      UUID          NOT NULL,          -- Sprint 6 (B0): copied from the item at record time
  category_id             UUID          NOT NULL REFERENCES ledger_categories(id),  -- Sprint 6 (B0): snapshot of the item's category
  recorded_by             UUID          NOT NULL,          -- Sprint 6 (B0)
  prev_next_due_date      DATE,                            -- Sprint 6 (B0): restored on reversal; NULL for irregular (S6-P0-6)
  linked_transaction_id   UUID,
  created_at              TIMESTAMPTZ   NOT NULL DEFAULT now(),
  idempotency_key         UUID          NOT NULL,
  reversed_at             TIMESTAMPTZ,                     -- Sprint 6 (B0)
  reversed_by             UUID,                            -- Sprint 6 (B0)
  reversal_transaction_id UUID,                            -- Sprint 6 (B0)
  ledger_attempts         SMALLINT      NOT NULL DEFAULT 0 CHECK (ledger_attempts >= 0),  -- Sprint 6 (B0): reconciliation sweep (RC-33, RC-34)
  last_republished_at     TIMESTAMPTZ,                     -- Sprint 6 (B0)
  ledger_failed_at        TIMESTAMPTZ,                     -- Sprint 6 (B0)
  UNIQUE (family_id, idempotency_key),
  FOREIGN KEY (family_id, recurring_payment_id) REFERENCES recurring_payments(family_id, id),
  FOREIGN KEY (family_id, payment_account_id) REFERENCES payment_accounts(family_id, id),        -- Sprint 6 (B0)
  FOREIGN KEY (family_id, recorded_by) REFERENCES family_members(family_id, id),                 -- Sprint 6 (B0)
  FOREIGN KEY (family_id, reversed_by) REFERENCES family_members(family_id, id),                 -- Sprint 6 (B0)
  FOREIGN KEY (family_id, linked_transaction_id) REFERENCES ledger_transactions(family_id, id),
  FOREIGN KEY (family_id, reversal_transaction_id) REFERENCES ledger_transactions(family_id, id) -- Sprint 6 (B0)
);
```

*Sprint 6 (`B0`, 2026-12-14, `IMP-0`)*: the marked columns and FKs of both tables were added **in place** to `20260616000012`–`20260616000013` (the dev schema must be re-created; still **46** migrations / **28** async indexes). The record's sweep columns mirror `debt_loan_payments` (`LN-51`). *Sprint 6 B1 (2026-12-14)*: the tables are served by `DsqlRecurringPaymentRepository`; the sweep's async index `idx_recurring_records_pending_ledger` (`20261214000001`, like `idx_loan_payments_pending_ledger`) makes the total **47** migrations / **29** async indexes.

---

### 1.6 Budgets & Planning Context

#### `budget_monthly_budgets`
```sql
CREATE TABLE budget_monthly_budgets (
  id                          UUID PRIMARY KEY,  -- CHECK budget_monthly_budgets_id_uuid_v4
  family_id                   UUID          NOT NULL REFERENCES family_families(id),
  year_month                  CHAR(7)       NOT NULL,  -- 'YYYY-MM'
  total_income_expected_value NUMERIC(19,4) NOT NULL,
  total_income_currency       CHAR(3)       NOT NULL,
  status                      VARCHAR(20)   NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','active')),
  created_at                  TIMESTAMPTZ   NOT NULL DEFAULT now(),
  created_by                  UUID          NOT NULL,  -- Sprint 6 (B0): the Owner who created the draft (S6-P0-7)
  approved_at                 TIMESTAMPTZ,
  approved_by                 UUID,
  UNIQUE (family_id, year_month),
  UNIQUE (family_id, id),
  FOREIGN KEY (family_id, created_by) REFERENCES family_members(family_id, id),  -- Sprint 6 (B0)
  FOREIGN KEY (family_id, approved_by) REFERENCES family_members(family_id, id)
);
```

#### `budget_envelopes`
```sql
CREATE TABLE budget_envelopes (
  id                  UUID PRIMARY KEY,  -- CHECK budget_envelopes_id_uuid_v4
  family_id           UUID          NOT NULL REFERENCES family_families(id),
  budget_id           UUID          NOT NULL,
  category_id         UUID          NOT NULL REFERENCES ledger_categories(id),
  kind                VARCHAR(16)   NOT NULL CHECK (kind IN ('committed','discretionary')),  -- Sprint 6 (B0, S6-P0-8)
  limit_amount_value  NUMERIC(19,4) NOT NULL,
  limit_currency      CHAR(3)       NOT NULL,
  order_index         SMALLINT      NOT NULL DEFAULT 0,
  alert_threshold_percent SMALLINT  NOT NULL DEFAULT 80 CHECK (alert_threshold_percent BETWEEN 1 AND 100), -- ADR-0025 D6 (Sprint 5 B0)
  UNIQUE (budget_id, category_id),
  FOREIGN KEY (family_id, budget_id) REFERENCES budget_monthly_budgets(family_id, id)
);
```

#### `planning_savings_goals`
```sql
CREATE TABLE planning_savings_goals (
  id                  UUID PRIMARY KEY,  -- CHECK planning_savings_goals_id_uuid_v4
  family_id           UUID          NOT NULL REFERENCES family_families(id),
  name                VARCHAR(200)  NOT NULL,
  target_amount_value NUMERIC(19,4) NOT NULL,
  target_currency     CHAR(3)       NOT NULL,
  target_date         DATE,
  linked_account_id   UUID,
  color               VARCHAR(7),
  icon                VARCHAR(50),
  status              VARCHAR(20)   NOT NULL DEFAULT 'in_progress' CHECK (status IN ('in_progress','achieved','cancelled')),
  created_at          TIMESTAMPTZ   NOT NULL DEFAULT now(),
  deleted_at          TIMESTAMPTZ,
  UNIQUE (family_id, id),
  FOREIGN KEY (family_id, linked_account_id) REFERENCES payment_accounts(family_id, id)
);
```

#### `goal_contributions`
```sql
CREATE TABLE goal_contributions (
  id                    UUID PRIMARY KEY,  -- CHECK goal_contributions_id_uuid_v7
  goal_id               UUID          NOT NULL,
  family_id             UUID          NOT NULL REFERENCES family_families(id),
  amount_value          NUMERIC(19,4) NOT NULL,
  amount_currency       CHAR(3)       NOT NULL,
  contributed_date      DATE          NOT NULL,
  source_account_id     UUID,                              -- Sprint 6 (B0): NULL = money not taken from a family account
  destination_account_id UUID,                             -- Sprint 6 (B0): snapshot of the goal's linked_account_id at record time
  recorded_by           UUID          NOT NULL,            -- Sprint 6 (B0)
  note                  VARCHAR(200),                      -- Sprint 6 (B0, S6-P0-11)
  linked_transaction_id UUID,
  created_at            TIMESTAMPTZ   NOT NULL DEFAULT now(),
  idempotency_key       UUID          NOT NULL,
  reversed_at           TIMESTAMPTZ,                       -- Sprint 6 (B0)
  reversed_by           UUID,                              -- Sprint 6 (B0)
  reversal_transaction_id UUID,                            -- Sprint 6 (B0)
  ledger_attempts       SMALLINT      NOT NULL DEFAULT 0 CHECK (ledger_attempts >= 0),  -- Sprint 6 (B0): reconciliation sweep (SG-35, SG-36)
  last_republished_at   TIMESTAMPTZ,                       -- Sprint 6 (B0)
  ledger_failed_at      TIMESTAMPTZ,                       -- Sprint 6 (B0)
  UNIQUE (family_id, idempotency_key),
  FOREIGN KEY (family_id, goal_id) REFERENCES planning_savings_goals(family_id, id),
  FOREIGN KEY (family_id, source_account_id) REFERENCES payment_accounts(family_id, id),         -- Sprint 6 (B0)
  FOREIGN KEY (family_id, destination_account_id) REFERENCES payment_accounts(family_id, id),    -- Sprint 6 (B0)
  FOREIGN KEY (family_id, recorded_by) REFERENCES family_members(family_id, id),                 -- Sprint 6 (B0)
  FOREIGN KEY (family_id, reversed_by) REFERENCES family_members(family_id, id),                 -- Sprint 6 (B0)
  FOREIGN KEY (family_id, linked_transaction_id) REFERENCES ledger_transactions(family_id, id),
  FOREIGN KEY (family_id, reversal_transaction_id) REFERENCES ledger_transactions(family_id, id) -- Sprint 6 (B0)
);
```

*Sprint 6 (`B0`, 2026-12-14, `IMP-0`)*: `budget_monthly_budgets.created_by`, `budget_envelopes.kind` and the marked `goal_contributions` columns and FKs were added **in place** to `20260616000014`, `20260616000015` and `20260616000017`. *Sprint 6 B3 (2026-12-15)*: `budget_*` served by `DsqlBudgetRepository`. *Sprint 6 B5 (2026-12-15)*: `planning_savings_goals` and `goal_contributions` are served by `DsqlSavingsGoalRepository`, and async sweep index `idx_goal_contributions_pending_ledger` (`20261215000001`) brings the workspace total to **48** migrations / **30** async indexes.

---

### 1.7 Currency & Exchange Context

#### `exchange_rates`
```sql
CREATE TABLE exchange_rates (
  id             UUID PRIMARY KEY,  -- CHECK exchange_rates_id_uuid_v7
  provider       VARCHAR(20)   NOT NULL CHECK (provider IN ('bnm','ecb')),
  base_currency  CHAR(3)       NOT NULL,
  quote_currency CHAR(3)       NOT NULL,
  rate           NUMERIC(18,8) NOT NULL CHECK (rate > 0),  -- 1 quote_currency = rate base_currency
  rate_date      DATE          NOT NULL,                   -- official date stated by the provider
  fetched_at     TIMESTAMPTZ   NOT NULL,                   -- audit only, never used for selection
  CONSTRAINT exchange_rates_distinct_pair CHECK (base_currency <> quote_currency),
  UNIQUE (provider, base_currency, quote_currency, rate_date)
);
```

*Sprint 5 (`B0`, ADR-0016 amendment 2026-12-10)*: `provider` and `rate_date` were added in place and the unique key moved from `fetched_at` to `(provider, base_currency, quote_currency, rate_date)`, so the fetcher inserts with `ON CONFLICT DO NOTHING`. *Sprint 5 B3*: `DsqlExchangeRateRepository` writes in batches of ≤ 500 rows (`store_all`, `FX-05`) and reads, in one `BEGIN READ ONLY` transaction, the latest row per provider with `rate_date <= on_date` for the direct pair, the inverse pair and the two MDL legs; `domain::fx::lookup_rate` picks from those (direct → inverse → cross via MDL, `FX-04`). `familyledger_app` needs `SELECT, INSERT` on this table (no `UPDATE`).

---

## 2. Asynchronous Indexes (30 Indexes)

Indexes are created asynchronously via `CREATE INDEX ASYNC` to respect Aurora DSQL rules (explicit `ASC`/`DESC` sort modifiers are omitted because Aurora DSQL index definitions do not support them; the planner uses backward index scans for `ORDER BY ... DESC`):

```sql
-- 1. Family Members & Invite Tokens
CREATE INDEX ASYNC idx_members_family ON family_members (family_id);
CREATE INDEX ASYNC idx_members_user ON family_members (user_id);
CREATE INDEX ASYNC idx_invite_tokens_family ON family_invite_tokens (family_id);

-- 2. Payment Accounts
CREATE INDEX ASYNC idx_accounts_family ON payment_accounts (family_id);

-- 3. Balance Snapshots
CREATE INDEX ASYNC idx_balance_snapshots_account ON account_balance_snapshots (account_id, year_month);

-- 4. Ledger Categories & Transactions
CREATE INDEX ASYNC idx_categories_family ON ledger_categories (family_id); -- added in Sprint 3 Slice B0
CREATE INDEX ASYNC idx_tx_family_time ON ledger_transactions (family_id, occurred_at, id);
CREATE INDEX ASYNC idx_tx_account_src ON ledger_transactions (source_account_id, occurred_at);
CREATE INDEX ASYNC idx_tx_account_dst ON ledger_transactions (destination_account_id, occurred_at);
CREATE INDEX ASYNC idx_tx_amendment_of ON ledger_transactions (family_id, amendment_of_id); -- added in Sprint 3 Slice B0
CREATE INDEX ASYNC idx_tx_account_src_created ON ledger_transactions (family_id, source_account_id, created_at); -- ADR-0006 watermark reads/sweep
CREATE INDEX ASYNC idx_tx_account_dst_created ON ledger_transactions (family_id, destination_account_id, created_at); -- ADR-0006 watermark reads/sweep
CREATE INDEX ASYNC idx_tx_account_src_deleted ON ledger_transactions (family_id, source_account_id, deleted_at); -- ADR-0006 soft-delete delta reads
CREATE INDEX ASYNC idx_tx_account_dst_deleted ON ledger_transactions (family_id, destination_account_id, deleted_at); -- ADR-0006 soft-delete delta reads

-- 5. Debt Loans & Payments
CREATE INDEX ASYNC idx_loan_kinds_family ON debt_loan_kinds (family_id);
CREATE INDEX ASYNC idx_loans_family ON debt_loans (family_id, status);
CREATE INDEX ASYNC idx_loan_payments ON debt_loan_payments (family_id, loan_id, paid_date, id); -- Sprint 4 B0 tenant-qualified keyset index
CREATE INDEX ASYNC idx_loan_payments_pending_ledger ON debt_loan_payments (linked_transaction_id, ledger_failed_at, last_republished_at, created_at, id); -- Sprint 4 debt_events pending ledgerization sweep (LN-51 order)
CREATE INDEX ASYNC idx_loan_payments_pending_reversal ON debt_loan_payments (reversal_transaction_id, ledger_failed_at, last_republished_at, created_at, id); -- Sprint 4 debt_events pending reversal sweep (LN-51 order)

-- 6. Recurring Payments
CREATE INDEX ASYNC idx_recurring_family ON recurring_payments (family_id, is_active);
CREATE INDEX ASYNC idx_recurring_due ON recurring_payments (next_due_date) WHERE is_active = true;
CREATE INDEX ASYNC idx_recurring_linked_loan ON recurring_payments (linked_loan_id) WHERE linked_loan_id IS NOT NULL AND deleted_at IS NULL; -- Sprint 6 B0: live links only (ADR-0010 amendment)
CREATE INDEX ASYNC idx_recurring_records ON recurring_payment_records (recurring_payment_id, paid_date);

-- 7. Savings Goals
CREATE INDEX ASYNC idx_goals_family ON planning_savings_goals (family_id, status);
CREATE INDEX ASYNC idx_goal_contributions ON goal_contributions (goal_id, contributed_date);
CREATE INDEX ASYNC idx_goal_contributions_pending_ledger ON goal_contributions (linked_transaction_id, ledger_failed_at, last_republished_at, created_at, id); -- Sprint 6 B5 planning_events sweep (SG-36)

-- 8. Exchange Rates
CREATE INDEX ASYNC idx_exchange_rates ON exchange_rates (base_currency, quote_currency, rate_date);
CREATE INDEX ASYNC idx_loans_linked_account ON debt_loans (family_id, linked_account_id); -- Sprint 5 B0: linking checks (LN-22..27)
CREATE INDEX ASYNC idx_repayment_plans_family ON debt_repayment_plans (family_id, strategy, generated_at, id); -- Sprint 5 B0: latest stored plan (LN-52)
```
