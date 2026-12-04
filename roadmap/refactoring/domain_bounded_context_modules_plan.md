# Domain Crate: Bounded-Context Modules (Variant A) — Implementation Plan

- **Status**: `Draft`. Decisions D1–D6 accepted by the human on 2026-12-04 with the recommended defaults. Phases 0–5 and 8 implemented on `refactor/domain-bounded-contexts` (2026-12-04), uncommitted pending human review; optional Phases 6 (per-context errors) and 7 (per-context events) not started. ADR-0023 written as `Proposed`.
- **Scope**: `backend/domain` only, plus import updates in `api`, `infrastructure`, `lambdas/*`. **No behaviour change.**
- **Branch**: `refactor/domain-bounded-contexts`, cut from `main` after `feat/sprint-3` is merged and **before** `feat/sprint-4` adds the Debt context. Land it as its own PR.
- **Goal**: make the code layout match [`bounded-contexts.md`](../../domain/bounded-contexts.md), with compiler-visible seams that a later split into one crate per context (Variant B) can reuse.

---

## 1. Today (measured 2026-12-04)

| Fact | Value |
| :--- | :--- |
| Layout | Layered by type: `entities/`, `value_objects/` (~20 files), `events/mod.rs`, `errors.rs`, `ports.rs` |
| Size | ~8,400 lines; `family.rs` 1,540, `transaction.rs` 1,476, `ports.rs` 504 |
| `DomainError` | One enum, ~55 variants (Money, Family, Accounts, Ledger mixed). ~410 `DomainError::` sites (domain 252, infrastructure 98, lambdas 63, api 2) |
| `DomainEvent` | One enum, 10 variants, ~100 sites (domain 73, lambdas 22, infrastructure 3) |
| Ports | 10 traits and ~15 helper types in one file |
| Cross-aggregate imports | `Transaction → Category`, `Transaction → ports::AccountAccess`, `AccountBalanceSnapshot → PaymentAccount` and `→ ports::LedgerMovement`. Nothing imports `family`. |
| Consumers | `family_service`, `accounts_service`, `ledger_service`, `snapshot_worker`, `api`, `infrastructure` (all `use domain::…`) |

## 2. Target layout

```
domain/src/
├── lib.rs
├── shared_kernel/
│   ├── ids.rs            (all typed IDs; macro-generated, includes IDs of future contexts)
│   ├── money.rs          (Money, SignedMoney, PositiveMoney, CurrencyCode)
│   ├── year_month.rs, hex_color.rs, text.rs (is_safe_display_text)
│   ├── authz.rs          (Role, Permission, DomainAction — ADR-0011, used by every context)
│   ├── error.rs          (money/currency/arith errors)         [Phase 6]
│   └── ports.rs          (EventPublisher, Updated<T> — used by family, accounts and category repos)
├── family/               (Family, FamilyMember, InviteToken; Email, FamilyName, InviteTokenHash,
│                          InviteTtl, MemberDisplayName, Relationship; FamilyRepository,
│                          MembershipReader, MemberAccess, summaries, TokenScope)
├── accounts/             (PaymentAccount, AccountBalanceSnapshot; AccountName, BankName, LastFour,
│                          AccountKind; PaymentAccountRepository, AccountSnapshotRepository,
│                          BalanceInputs, RebuildScope, RebuildInputs, StaleSnapshotAccount,
│                          LedgerMovement)
└── ledger/               (Category, Transaction; CategoryName/Icon, Tag, TransactionDescription,
                           CategoryKind, TransactionKind; CategoryRepository, TransactionRepository,
                           AccountAccessReader + AccountAccess, ExchangeRateReader,
                           FamilyCurrencyReader, RecordOutcome, AmendOutcome, filters)
```

Each context folder has `mod.rs` (public surface), plus `entity`/`value_objects`/`ports` (and `error`/`events` after Phases 6–7).

### Dependency rule (allowed `use crate::…` edges)

| Module | May import |
| :--- | :--- |
| `shared_kernel` | nothing |
| `family` | `shared_kernel` |
| `accounts` | `shared_kernel` |
| `ledger` | `shared_kernel`, `accounts` |
| future `debt` (Sprint 4) | `shared_kernel`, `accounts`, `ledger` |

Never: `family` → anything else, `accounts` → `ledger`/`family`, any back-edge.

### Two cycle-breakers (needed because today's code is not acyclic across contexts)

1. **`LedgerMovement`** is a ledger read-model that `accounts` needs for balances and snapshots. It moves to `accounts::ports` as *the input shape accounts requires*; infrastructure fills it from the `ledger_transactions` table. This keeps the edge `ledger → accounts` only.
2. **`AccountAccess` / `AccountAccessReader`** is what `ledger` needs from accounts (kind, currency, owner). It lives in `ledger::ports` (consumer-owned port). It uses `accounts::AccountKind`, which is an allowed edge.

## 3. Decisions (all accepted 2026-12-04, defaults taken)

D4 stays a checkpoint: after Phase 6 lands, confirm whether to do Phase 7.

| # | Decision | Accepted |
| :--- | :--- | :--- |
| D1 | IDs: all in `shared_kernel::ids`, or each context owns its own? | **All in kernel for now.** Ledger holds `MemberId`/`FamilyId`/`AccountId`; per-context IDs would add `ledger → family` edges for no gain. Future-context IDs (`LoanId`, `GoalId`, …) move into their context when it is built. |
| D2 | `Role`/`Permission`/`DomainAction` location | **`shared_kernel::authz`.** Every aggregate authorises with them (ADR-0011); they are not family-internal. |
| D3 | Split `DomainError` per context? | **Yes, as Phase 6 (separate PR).** Biggest churn (~410 sites) but it shrinks the api mapping table into per-context functions and is the precondition for Variant B. |
| D4 | Split `DomainEvent` per context? | **Defer to Phase 7 and decide after Phase 6.** Events are the *published language* between contexts, so a single registry enum is defensible. ~100 sites. Wire format must stay byte-identical. |
| D5 | Also break up the 1.5k-line files (`family.rs`, `transaction.rs`)? | **Separate follow-up** (submodules `record`/`amend`/`delete`/`fx` etc.). Moving and splitting in one diff is unreviewable. |
| D6 | Keep temporary compat re-exports at old paths while migrating? | **Yes**, removed in Phase 5, so each phase compiles without touching every consumer. |

## 4. Phases

Every phase ends green on the **same gate** and is a separate commit (Phases 6 and 7 are separate PRs): `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace` (baseline: **397 passed, 42 ignored**), `cargo test -p domain --test spec_traceability`, and the Layer 2a PG16 suite compiles (it runs on the Docker machine).

| # | Phase | Work | Risk / note | Est. |
| :--- | :--- | :--- | :--- | :--- |
| 0 | **Safety net** | (a) Golden-JSON tests pinning the serialized form of all 10 `DomainEvent` variants and `detail_type()` (wire contract to EventBridge and `snapshot_worker`). (b) New `domain/tests/module_boundaries.rs`: parses `src/<ctx>/**/*.rs` for `use crate::…` / `crate::…` paths and fails on any edge not in §2's table. Starts as a warn-list until Phase 4, then enforcing. (c) Record the baseline test counts. | The boundary test is what replaces Cargo's enforcement in Variant A. | 0.25 d |
| 1 | **`shared_kernel`** | `git mv` ids, money family, `year_month`, `hex_color`, `role.rs`→`authz.rs`; `value_objects/mod.rs` keeps `pub use shared_kernel::…` compat re-exports. | Pure moves; fixes `crate::value_objects::…` paths inside moved files. | 0.25 d |
| 2 | **`family`** | Move `entities/family.rs`, its value objects and `FamilyRepository`, `MembershipReader`, `MemberAccess`, summary types, `TokenScope` (used only by `family_repository` and the family handlers) out of `ports.rs`. `Updated<T>` is shared by three contexts, so it goes to the kernel in Phase 1. | Zero outgoing edges except kernel, so the safest context first. | 0.25 d |
| 3 | **`accounts`** | Move `payment_account`, `account_balance_snapshot`, `account_fields`, `AccountKind`, the two account ports, `BalanceInputs`/`RebuildScope`/`RebuildInputs`/`StaleSnapshotAccount`, and **`LedgerMovement`** (cycle-breaker 1). | `kinds.rs` is split: `AccountKind` here, `CategoryKind`/`TransactionKind` in Phase 4. | 0.25 d |
| 4 | **`ledger`** | Move `category`, `transaction`, `ledger_fields`, `CategoryKind`/`TransactionKind`, ledger ports and outcome/filter types, plus `AccountAccess(+Reader)` (cycle-breaker 2), `ExchangeRateReader`, `FamilyCurrencyReader`. Switch the boundary test to enforcing. `ports.rs`, `entities/`, old `value_objects/` mods become empty and are deleted. | Largest move (~2k lines), but no logic edits. | 0.5 d |
| 5 | **Consumers + remove compat** | Update `use domain::…` in `api` (6 mentions), `infrastructure` (31), `accounts_service` (9), `family_service` (10), `ledger_service` (12), `snapshot_worker` (3), `cognito_pre_signup` (2) and the `domain/tests/*` imports; delete compat re-exports; fix `lib.rs` crate docs. | Compile-driven; no semantic edits. | 0.25 d |
| 6 | **Per-context errors** *(D3, own PR)* | `FamilyError`, `AccountsError`, `LedgerError`, `KernelError` (+ `From` for `nutype` errors in their own context). `DomainError` becomes a wrapper enum with `#[error(transparent)] #[from]` per context. Ports return the owning context's error; cross-context calls convert with `?`. `api/src/errors.rs` mapping splits into one exhaustive function per context, each <40 lines (also clears today's accepted >40-line table). | Largest churn (~410 sites). Exhaustive `match` (no `_` arm) keeps R8 guarantees. Do not `Edit` by hand across hundreds of sites: use per-file `replace_all` edits. | 1 d |
| 7 | **Per-context events** *(D4, own PR)* | `FamilyEvent`, `AccountsEvent`, `LedgerEvent`; `DomainEvent` becomes `#[serde(untagged)]` over them (inner enums keep `#[serde(tag = "event_type")]`, so the wire form is unchanged). `occurred_at`/`family_id`/`detail_type` delegate. Aggregates return their own event type; `EventPublisher` still takes `DomainEvent`. | Phase 0 golden tests are the proof. Untagged deserialization gives weaker error messages; only the worker deserializes. | 0.75 d |
| 8 | **Docs and governance** | New ADR `0023-domain-crate-bounded-context-modules.md` as **`Proposed`** (never `Accepted` by the AI). Update `backend-rust.md` (domain section + dependency rule), `bounded-contexts.md` (code-path mapping), `testing-strategy.md` and ADR-0008/0020 path references, `backend/README.md`, Sprint 3/4 plan path mentions, `AGENTS.md` reading order if it names files. | Grep for `domain/src/entities`, `domain::entities`, `ports.rs` to find all references. | 0.25 d |

**Total:** Variant A core (Phases 0–5 and 8) ≈ **2 days**; Phases 6–7 add ≈ **1.75 days**.

## 5. What does not change

- Specs (`backend/specs/**`) and `domain/tests/{vo,fm,ac,ld}_*.rs` stay where they are, so `spec_traceability` needs no edits. Test files keep citing rule IDs.
- Database schema, migrations, SAM templates, API routes and JSON bodies, event wire format.
- `domain` still has zero I/O dependencies.

## 6. Risks

| Risk | Mitigation |
| :--- | :--- |
| Hidden cycles surface during moves | §2 pre-resolves the two known ones. The boundary test (Phase 0) fails fast on any other. |
| Mixed move + edit diffs get unreviewable | Moves via `git mv` first, edits second, in separate commits within a phase; history follows the files. |
| Event wire format drifts (Phase 7) | Golden JSON tests added **before** any change (Phase 0), both serialize and deserialize. |
| A convention-only boundary decays | Enforcing boundary test (Phase 4 onward), run in `cargo test --workspace`. |
| Merge conflicts with Sprint 4 | Do it between the S3 merge and the S4 branch; nothing else touches `domain` in that window. |
| PG16 suite cannot run on this machine | Phases only change paths; compile coverage (`--all-targets`) plus a Docker run of `cargo test -p infrastructure -- --ignored` before merge. |

## 7. Exit criteria

- [ ] Gate green after every phase; test counts equal baseline (plus new Phase 0 tests).
- [ ] No `use crate::` edge outside §2's table (enforced by `module_boundaries`).
- [ ] `domain/src/{entities,value_objects,ports.rs}` and compat re-exports are gone.
- [ ] Event golden tests unchanged before and after.
- [ ] Docs list synced; ADR-0023 is `Proposed`.
- [ ] Docker PG16 suite green before merge.
