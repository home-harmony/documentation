# 0025. REST API Contract and TypeScript DTO Conventions

* **Status**: Accepted (by the human, 2026-12-10)
* **Date**: 2026-12-10
* **Deciders**: Project Owner / AI Architecture Advisor
* **Builds on**: [ADR-0002](0002-keyset-pagination.md) (keyset pagination), [ADR-0005](0005-decimal-precision-money.md) (exact decimal money), [ADR-0021](0021-angular-spa-architecture-and-ui-library.md) (Angular SPA, RFC 9457 errors), [ADR-0024](0024-retain-angular-over-svelte.md) (`httpResource` data loading)
* **Contract document**: [`architecture/api-design.md`](../architecture/api-design.md)

---

## Context and Problem Statement

Every JSON body the Rust services send is parsed by the Angular SPA into a TypeScript object, so
the HTTP contract and the client's DTO types are one design problem. Four sprints of endpoints
have settled most conventions by habit: snake_case fields, decimal-string money, UUID string IDs,
RFC 9457 errors, `{ items, next_cursor, has_more }` lists. None of this is written down in one
place, and a few fields already drift from the habit:

* `paid_at` and `opened_at` hold calendar dates (`YYYY-MM-DD`), while every other `_at` field is an
  RFC 3339 timestamp and the other date fields end in `_date` (`next_payment_date`,
  `expected_payoff_date`).
* Booleans mix `is_`/`has_`/`can_` names (`is_system`, `has_more`, `can_amend`) with
  `included_in_budget`.
* Responses are typed only at compile time. `httpResource<T>()` trusts the server, so a contract
  drift shows up as `undefined` deep in a template, not at the boundary.
* The roadmap adds clients that do not deploy with the API (a mobile app, SDUI cards,
  [ADR-0018](0018-ai-native-modular-platform-and-sdui.md)), so additive evolution needs a rule
  before the first one ships.

Which conventions should the API and the TypeScript client follow, and how are they enforced?

---

## Decision Drivers

* **One name per field.** Agents write most of the code; two spellings of every field (wire and
  client) double the surface for mistakes.
* **Exactness.** JSON numbers are only interoperable as IEEE 754 doubles; integers are exact only
  in `[-(2^53)+1, 2^53-1]` (RFC 7159 §6, carried into RFC 8259). Money and IDs must not pass
  through a JS `number`.
* **Fail at the boundary.** A malformed or drifted response should fail where it is parsed, with a
  clear error, not inside a component.
* **Additive evolution.** New fields and enum values must not break an older client.
* **Small bundles.** Debt chunks stay ≤ 30 KB gzip (`UI-3`).
* **Least churn.** Keep what already works; change names only while the API is pre-production.

### Sources reviewed (2026-12-10)

| Source | Weight | Notes |
| :--- | :--- | :--- |
| [Zalando RESTful API Guidelines](https://opensource.zalando.com/restful-api-guidelines/) | High | Most complete; RFC 2119 levels with reasons. snake_case, RFC 3339, problem+json, cursors, opaque string IDs. |
| [SBB API Principles](https://schweizerischebundesbahnen.github.io/api-principles/restful/best-practices/) | High | camelCase bodies, snake_case query parameters, `…At` timestamps, extensible enums, cursors, problem+json. |
| [Azure Architecture Center: Web API design](https://learn.microsoft.com/en-us/azure/architecture/best-practices/api-design) | Medium | HTTP method and status semantics, PATCH formats, async `202`; no JSON naming rules. |
| [JSON:API recommendations](https://jsonapi.org/recommendations/) | Medium | camelCase members, ISO 8601, `filter[...]`; written for the JSON:API envelope we do not use. |
| [RFC 7159](https://www.rfc-editor.org/info/rfc7159/) (obsoleted by RFC 8259) | High | Number precision, unique member names, UTF-8. |
| [Google TypeScript Style Guide](https://google.github.io/styleguide/tsguide.html) | High | lowerCamelCase properties unless an external contract requires otherwise; `as` is unchecked; prefer `unknown` plus runtime checks. |
| [Zod](https://zod.dev/) | High | Schemas as the source of TS types (`z.infer`), `parse`/`safeParse`, codecs for the network boundary. |
| [unoexperto guidelines](https://github.com/unoexperto/rest-api-design-guidelines), [Strapi guide](https://strapi.io/blog/restful-api-design-guide-principles-best-practices) | Low | Thin; examples contradict their own rules (numeric IDs, mixed field case). |

The sources disagree on JSON field case (Zalando snake_case; SBB, JSON:API and Google TS
camelCase), enum value case (Zalando UPPER_SNAKE), versioning (URL, media type, or none) and
pagination (cursor vs offset). Those are the decisions below.

---

## Considered Options and Outcome

| # | Question | Options | Chosen |
| :--- | :--- | :--- | :--- |
| D1 | JSON field case | **A** snake_case on the wire and in TS DTOs · B snake_case wire, camelCase TS models with a mapping layer · C camelCase wire (`#[serde(rename_all = "camelCase")]`) | **A** |
| D2 | Runtime validation of responses | **A** Zod schemas at the HTTP boundary, via `httpResource`'s `parse` option, introduced gradually · B TS types generated from Rust (`ts-rs` / OpenAPI), no runtime check · C keep hand-written compile-time types only | **A**, with B as a later option for request types |
| D3 | Date vs timestamp names | **A** `_at` = RFC 3339 UTC timestamp, `_date` = `YYYY-MM-DD`; rename `paid_at`, `opened_at` · B `_on` for dates · C keep current names | **A** |
| D4 | Enum values | **A** lowercase snake_case strings, documented as extensible · B UPPER_SNAKE (Zalando) | **A** |
| D5 | `null` vs absent | **A** responses always carry every key (`null` for no value, `[]` for empty lists); requests omit optional fields; `PUT` uses `null` to clear · B allow omitted keys in responses | **A** |
| D6 | Boolean and unit names | **A** new booleans use `is_`/`has_`/`can_`; non-money numbers carry their unit · B no rule | **A** |
| D7 | Action endpoints and versioning | **A** verbs only as `POST` sub-resources; no API version while the SPA deploys with the API; additive-only once another client ships · B `/v1` URL prefix now · C media-type versions (Zalando) | **A** |

### Why

* **D1 A.** Rust already uses `#[serde(rename_all = "snake_case")]` throughout; Zalando requires
  snake_case; the Google TS guide allows an exception when "an external contract requires otherwise".
  Option B adds a mapper per resource and two names per field with no runtime gain. Option C
  rewrites every endpoint, spec, test fixture and DTO for no user benefit.
* **D2 A.** Angular's `httpResource` accepts `parse?: (value: TRaw) => TResult` (verified in
  `@angular/common` 22.3 type definitions), so a Zod schema's `.parse` plugs in without glue, and
  `z.infer` replaces the hand-written interface (one definition, not two). Generation from Rust (B)
  keeps the types in sync but checks nothing at runtime and adds a build step across repos.
* **D3 A.** Both Zalando and SBB reserve the `at` suffix for timestamps. Two fields break that today;
  renaming them is cheap now (pre-production, `IMP-0`) and breaking later.
* **D4 A.** The values are already lowercase everywhere (`credit_card`, `loan_payment`,
  `installment`); UPPER_SNAKE would change every enum for style alone. What matters is that clients
  tolerate new values: `balance_source` gains `"linked_account"` in Sprint 5.
* **D5 A.** This is already true: no response type uses `skip_serializing_if` (checked 2026-12-10;
  the only uses are in test helpers), so `Option::None` serializes as `null`. Writing it down keeps
  it true. The `PUT`-`null`-clears rule is the one exception to "null and absent mean the same"
  (Zalando, SBB), and it is explicit.
* **D7 A.** The API has one client, deployed from the same release, so a version prefix adds
  nothing today. The constraint that matters later is backward compatibility, which D2's tolerant
  schemas and D4's extensible enums support.

---

## Decision: the conventions

### Wire format (backend, `api-design.md`)

1. **Field names** are snake_case ASCII (`[a-z][a-z0-9_]*`). Arrays have plural names; objects
   singular. Foreign keys end in `_id` (`loan_kind_id`), lists of them in `_ids`.
2. **Top-level bodies** are always JSON objects, never bare arrays.
3. **IDs** are UUID strings; the version is part of the contract (v7 for time-ordered entities, v4
   otherwise, `api-design.md` §1).
4. **Money** is `{ "amount": "<decimal string>", "currency": "<ISO 4217>" }`
   ([ADR-0005](0005-decimal-precision-money.md)). Other exact decimals (rates, percentages) are
   decimal strings with the unit in the name (`annual_interest_rate_percent: "24.99"`). Integers
   that cannot exceed 2^53 (counts, indexes, day numbers) may be JSON numbers.
5. **Time.** `…_at` fields are RFC 3339 timestamps in UTC with `Z`. `…_date` fields are
   `YYYY-MM-DD`. Year-months are `YYYY-MM` named `year_month` or `…_month`. No epoch numbers.
6. **Enums** are lowercase snake_case strings. Every enum is **extensible**: adding a value is not a
   breaking change, and clients must render an unknown value with a neutral fallback.
7. **Null and absent.** Responses include every documented key; `null` means "no value"; empty
   lists are `[]`. In requests, an omitted optional field means "not provided"; on `PUT` an explicit
   `null` clears a nullable field. Request bodies reject unknown fields (`deny_unknown_fields`,
   `400 INVALID_JSON`), so a misspelled field fails instead of being silently ignored; responses may
   gain fields at any time. *(Today only `debt_planner_service` request DTOs reject unknown fields;
   `family_service`, `accounts_service` and `ledger_service` ignore them. See Rollout step 2.)*
8. **Booleans** added from now on start with `is_`, `has_` or `can_` (`is_system`, `has_more`,
   `can_amend`). Query flags use `include_…` (`include_deleted`). Existing names stay.
9. **URLs** use plural kebab-case nouns, at most collection/item/collection deep
   (`/loans/{id}/payments`). A verb appears only as a `POST` sub-resource for an action that is not
   CRUD (`/transactions/{id}/amend`, `/loans/{id}/payments/{payment_id}/reverse`,
   `/loans/repayment-plan/generate`).
10. **Query parameters** are snake_case. Lists use `cursor` + `limit` (≤ 50) and return
    `{ items, next_cursor, has_more }`; no offsets, no total counts ([ADR-0002](0002-keyset-pagination.md)).
11. **Errors** are RFC 9457 `application/problem+json` with a stable `code`; extra members are
    snake_case (`missing_pairs`). Clients localize by `code`, never show `detail`.
12. **Writes** that create ledger or payment rows carry `idempotency_key` (UUID) in the body.
    `PUT` replaces the editable fields of a resource; `PATCH` is used only for a named sub-part
    (`/members/{mid}/role`).
13. **Versioning.** No version segment while the SPA is the only client and deploys with the API.
    Once another client ships, changes are additive only (new optional request fields, new response
    fields, new enum values); anything else needs a new endpoint or a version decision in a new ADR.

### TypeScript client (`frontend-web/`)

14. **Wire types keep wire names.** Types that mirror the API live in `models/` files, end in `Dto`
    (or `Request`/`Response`), are `readonly`, and use the wire's snake_case. All other TS
    identifiers follow the Google style guide (lowerCamelCase, `Id` not `ID`). If the ESLint
    `naming-convention` rule is enabled, `models/*-dto.ts` gets the documented exception.
15. **String unions, not `enum`.** Wire enums are string-literal unions (or `z.enum`).
16. **No unchecked casts on HTTP data.** No `as SomeDto` on a response body; data from `JSON.parse`
    or HTTP is `unknown` until checked.
17. **Zod at the boundary** (introduced gradually):
    * A resource's schema is the single definition; its type is `z.infer<typeof Schema>`.
    * `httpResource(() => url, { parse: Schema.parse })` validates reads; service methods parse
      write responses the same way.
    * Objects use the default `z.object` (unknown keys stripped), never `z.strictObject`, so new
      server fields do not break old clients.
    * Enums that the server may extend are parsed tolerantly (`z.enum([...]).or(z.string())` or a
      `.catch()` fallback), so an unknown value reaches the UI's fallback instead of failing the
      whole response.
    * Money and decimal strings stay strings (`z.string().regex(...)`); no codec turns them into
      `number`. Dates may stay strings; converting to `Date` is a per-feature choice.
    * A parse failure surfaces like a server error (the existing error card), and is logged with
      the schema path.
18. **Money arithmetic** stays in `bigint` scaled units (`decimalToScaledUnits` /
    `scaledUnitsToDecimal`); `Number()` only for small integers (days, months, indexes).

---

## Consequences

### Positive

* One written contract that agents and reviewers can check against; the existing habits become
  rules.
* One name per field across Rust, JSON and TypeScript.
* Contract drift fails at the boundary with a schema path, and schemas replace hand-written DTO
  interfaces rather than adding to them.
* New fields and enum values are safe for older clients before a mobile client exists.

### Negative / trade-offs

* snake_case in TypeScript DTOs deviates from the Google style guide default; the exception is
  confined to `models/`.
* Zod adds bundle weight. Zod 4 states a ~2 KB gzip core; `zod/mini` was not measured yet. The
  pilot must show the debt chunks still fit `UI-3` (≤ 30 KB gzip).
* Runtime parsing costs CPU on large responses (repayment-plan projections up to 600 months);
  measure on the pilot.
* Renaming `paid_at` → `paid_date` and `opened_at` → `opened_date` touches the backend DTOs, specs
  (`LN-*` rules that name the field), `api-design.md`, frontend DTOs and tests, and needs the dev
  stack redeployed together with the SPA.

---

## Compliance & Rollout

1. **On acceptance:** `api-design.md` gets a short "Conventions" section pointing here; the
   frontend and backend rules files reference rules 1–18; the 2-axis code review checks new
   endpoints and DTOs against them.
2. **Renames (D3), before Sprint 5 production:** `paid_at` → `paid_date` (loan payments, request and
   response) and `opened_at` → `opened_date` (loans). One coordinated change across `backend/`,
   `frontend-web/` and `documentation/`, with spec rules updated by the human. In the same change,
   add `#[serde(deny_unknown_fields)]` to the request DTOs of `family_service`, `accounts_service`
   and `ledger_service` (rule 7), after checking that the SPA sends no extra fields.
3. **Zod pilot (D2), Sprint 5:** add `zod` to `frontend-web`, convert the `debt-planner` DTOs to
   schemas, wire `parse` into its `httpResource` calls, and record the bundle and parse-time
   numbers. Roll out to other features only if the pilot stays within budget.
4. **Existing names that predate rule 8** (`included_in_budget`) are not renamed.
