# 0007. Loan Kind as Extensible Dictionary (System + Family-Defined)

* **Status**: Accepted (revised 2026-12-04 — seeder, family kind management; originally Accepted 2026-08-26) — see [Revision 2026-12-04](#revision-2026-12-04--sprint-4-phase-0)
* **Date**: 2026-08-26 (revised 2026-12-04)
* **Deciders**: Dmitri Astafiev
* **Related**: [`sprint_4_plan.md`](../roadmap/sprint-4/sprint_4_plan.md) (`S4-P0-6`, `S4-P0-7`, `S4-P0-10`), [`sprint_4_decisions.md`](../roadmap/sprint-4/sprint_4_decisions.md)

## Context and Problem Statement

The original `debt_loans.kind` column was constrained by a `VARCHAR CHECK(kind IN ('mortgage','car_loan','personal_loan','credit_card','other'))` clause. This hard-coded set omits many common real-world loan types: `student_loan`, `medical_debt`, `payday_loan`, `heloc`, `business_loan`, and `family_loan`, among others. Each of these has distinct repayment dynamics important to the debt planner (e.g., payday loans carry extreme APRs that the avalanche strategy must prioritise; HELOCs have a revolving draw period). Additionally, different families may use different terminology — a family in Romania might want "Credit Prima Casa" as a loan kind, while a US household might want "PSLF-eligible student loan". A `CHECK` constraint cannot accommodate per-family vocabulary, and extending the enum requires a schema migration for every addition.

## Decision Drivers

* **Extensibility** — new system-wide loan kinds must be addable without a schema migration touching `debt_loans`.
* **Localisation and family autonomy** — families must be able to define their own loan kind labels in their preferred language or terminology.
* **Debt planner accuracy** — the planner's avalanche/snowball logic must be able to identify high-interest categories (e.g., payday loans) by code, not free-text label.
* **Ubiquitous language** — the domain should not force users to map their real-world instruments to an ill-fitting fixed vocabulary.

## Considered Options

1. **Hard-coded `CHECK` constraint enum** — extend the existing `CHECK` list with additional values.
2. **Single global dictionary table** — `debt_loan_kinds` with system-wide entries only (`family_id` always NULL); families cannot add custom kinds.
3. **Dictionary table with system and family rows** — `debt_loan_kinds` with `family_id NULL` for system-wide entries and a specific `family_id` for per-family custom entries.

## Decision Outcome

Chosen option: **Option 3 — Dictionary table with system and family rows**, because it simultaneously satisfies the system taxonomy requirement (debt planner can reference stable `code` values) and the family autonomy requirement (custom rows scoped by `family_id`).

Option 1 is rejected because every new loan type requires a schema migration and a code deployment; it cannot support per-family terminology.

Option 2 is rejected because it does not allow families to create custom labels or localise kind names.

### Schema Change

Replace `debt_loans.kind VARCHAR(30) CHECK(...)` with `debt_loans.loan_kind_id UUID NOT NULL` (FK → `debt_loan_kinds.id`).

Add the dictionary table:

```sql
CREATE TABLE debt_loan_kinds (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  family_id   UUID,              -- NULL = system-wide standard kind
  code        VARCHAR(50)  NOT NULL,
  name        VARCHAR(200) NOT NULL,
  is_system   BOOLEAN      NOT NULL DEFAULT false,
  sort_order  SMALLINT     NOT NULL DEFAULT 0,
  deleted_at  TIMESTAMPTZ
);
```

**System seed rows** (`family_id = NULL`, `is_system = TRUE`) inserted in the initial migration:

| code | name |
|:---|:---|
| `mortgage` | Mortgage |
| `car_loan` | Car Loan |
| `personal_loan` | Personal Loan |
| `credit_card` | Credit Card |
| `student_loan` | Student Loan |
| `medical_debt` | Medical Debt |
| `payday_loan` | Payday Loan |
| `heloc` | Home Equity Line of Credit (HELOC) |
| `business_loan` | Business Loan |
| `family_loan` | Family Loan |
| `other` | Other |

Family-defined kinds have `family_id` set to the creating family's UUID, `is_system = FALSE`, and a `name` provided by the family administrator. They are soft-deleted via `deleted_at`.

### Positive Consequences

* Families can name loan types in their own language or terminology without modifying any system tables.
* System taxonomy is richer and covers the most common loan types the debt planner needs to identify by stable `code` values.
* New system kinds can be added by inserting seed rows in a data migration rather than altering the `CHECK` constraint.
* `deleted_at` supports soft-deleting custom kinds without breaking historical loans that referenced them.

### Negative Consequences / Trade-offs

* A `JOIN` to `debt_loan_kinds` is now required to display the loan kind name in the API response.
* The seed migration must be maintained; if the seed is absent, loan registration fails at the FK constraint.
* Family-kind `code` values are not globally unique, so the debt planner must use system kinds (identified by `is_system = TRUE`) for business logic, not arbitrary family codes.

## Compliance & Invariants

* `debt_loans` **must** reference `loan_kind_id UUID NOT NULL` (FK → `debt_loan_kinds.id`); the old `kind VARCHAR CHECK(...)` column must be dropped in the same migration that creates `debt_loan_kinds`.
* All system seed rows **must** be inserted in the schema migration and must not be hard-coded in application code.
* Family kinds are exposed and managed via the API:
  * `GET /loan-kinds` — returns system kinds merged with the requesting family's custom kinds.
  * `POST /loan-kinds` — creates a custom kind scoped to the requesting family; requires `Owner` or `Member` role.
* The debt planner **must** identify high-priority categories (e.g., payday loans) by the stable system `code` field, never by the mutable `name` field.
* System kinds (`is_system = TRUE`) **must not** be modifiable or deletable via the API.

---

## Revision 2026-12-04 — Sprint 4 Phase 0

*Accepted by the human on 2026-12-04.*

**Revision context.** Implementing this ADR in Sprint 4 exposed three gaps: (1) the project's migration rules ban DML in `.sql` files (`migration_invariants.rs`), so seed rows cannot live "in the schema migration"; (2) `UNIQUE (family_id, code)` does not deduplicate system rows, because `family_id` is `NULL` for them and `NULL`s never collide; (3) the API lists only `GET` and `POST`, so a family cannot fix or retire its own kinds. Decisions `S4-P0-6` and `S4-P0-7` (A), taken by the human on 2026-12-04, resolve them. The option chosen above (system + family rows) is unchanged.

### Changes

1. **Seeding.** System kinds are inserted by an **idempotent Rust seeder** in `infrastructure/src/db/seed.rs`, run by `migrate_runner` after the migrations — the same mechanism as the system ledger categories. Every system kind has a **deterministic UUID** (`Uuid::from_u128` constant); the seeder inserts with `ON CONFLICT (id) DO NOTHING`, so running it twice leaves the same rows. Adding a system kind is a seeder change plus a `migrate_runner` run; migrations stay DDL-only. Renaming an existing system kind is not covered by this insert-only seeder and needs its own change.
2. **Family kind management.** In addition to `GET` / `POST /loan-kinds`:
   - `PUT /loan-kinds/{id}` renames a family kind (`name` only).
   - `DELETE /loan-kinds/{id}` soft-deletes a family kind. Loans that already reference it keep their FK and still show its name; a deleted kind is not offered for new or edited loans (`410`).
   - `PUT`/`DELETE` on a system kind → `409 CANNOT_MODIFY_SYSTEM_LOAN_KIND`.
3. **Family kind `code`** is generated by the server (`custom_` + 12 random hex characters), never supplied by the user. The user provides only `name` (`LoanKindName`, 1..=200 characters).
4. **Authorization** (`S4-P0-6`). Reading kinds reuses the debt read check (`Role::assert_debt_access`). Creating, renaming and deleting family kinds requires `DomainAction::ManageLoans` (Owner / Member).
5. **Credit-card kind** (`S4-P0-10`, Sprint 5). Only a loan with the system `credit_card` kind may be linked to a `CreditCard` payment account, and its kind is locked while linked.

### Superseded clauses

| Original text | Replaced by |
| :--- | :--- |
| "System seed rows … inserted in the initial migration" | Change 1 (Rust seeder, deterministic UUIDs) |
| Positive consequence "inserting seed rows in a data migration" | Change 1 |
| Negative consequence "The seed migration must be maintained" | The seeder must be maintained; `migrate_runner` runs it on every deploy |
| Compliance "must be inserted in the schema migration and must not be hard-coded in application code" | Seed rows live in the seeder (infrastructure code, not domain or API code) |
| Compliance API list (`GET`, `POST`) | Change 2 adds `PUT` / `DELETE` for family kinds |

---

## Amendment 2026-12-08 — Pre-Implementation Alignment

* **Status**: Accepted (by the human on 2026-12-08; see [`sprint_4_decisions.md`](../roadmap/sprint-4/sprint_4_decisions.md))

1. **Seeded UUID version check** (`f1f4ca5`): `debt_loan_kinds.id` carries `CONSTRAINT debt_loan_kinds_id_uuid_v4`, so every deterministic `Uuid::from_u128` constant in `infrastructure/src/db/seed.rs` must carry RFC 9562 version nibble `4` and variant nibble `8..b` (verified via `LoanKindId::try_from_uuid`).
2. **Authorization naming** (`e4c9257`): Change 4's `DomainAction::ManageLoans` is renamed to `FamilyMemberCapability::ManageLoans` (`FamilyActor` / `DEBT_ROUTE_POLICIES` in `api::auth`), and debt read uses `FamilyMemberCapability::ViewLoans` (`Role::assert_debt_access`).
