---
name: advisory-review
description: Run a structured, altitude-aware advisory review of one design hub entity (SYS, ACT, EXT, FLW, CMP, CTR, DOM, EPC, STR, VER, NFR, or an RFC/ADR) and record the findings as a REV file under design/governance/reviews/. Use when asked to review a design entity, check whether it is ready to be approved, or run a review pass.
---

# Skill: Advisory Review (`REV`)

Run a structured, altitude-aware advisory review against a target design entity and record the findings as a `REV` file under `design/governance/reviews/`.

## Inputs
- **Target ID:** Any design entity ID (e.g., `SYS-001`, `CMP-001`, `CTR-001`, `DOM-001`, `STR-001`), or an `RFC` or `ADR` (a `REV`'s `affects` may target those too).
- **Owner:** Reviewer handle (`@name` or `@org/team`). Use a real handle: the template placeholder `@handle` is rejected once an entity is live.
- **Pass Number:** Defaults to `1` (increment if reviewing revisions after a prior `REV`).

## Step 1: Load Scoped Context
Follow `AGENTS.md` Section 3—do not scan the whole repository.

1. Look up the Target ID in `INDEX.md` (or `.hub/graph.json`) to resolve its path, status, altitude, and reverse links.
2. Read the target entity file.
3. Load `design/00-foundations/glossary.md` and any `active` `NFR` files linked via `governed_by` (plus any repo-wide `NFR`s relevant to the target's domain).
4. Load higher-altitude constraints:
   - **If `context` (`SYS`, `ACT`, `EXT`, `FLW`):** Load `design/01-context/system-context.md` and `conceptual-domain.md`.
   - **If `logical` (`CMP`, `CTR`, `DOM`):** Load the target's `parent`, linked `CTR`/`DOM`/`EXT` files, any `accepted` `ADR`s in `governed_by`, and `.hub/project.yaml` (if present) when reviewing a `CMP`.
   - **If `execution` (`EPC`, `STR`, `VER`):** Load the parent `EPC`, all `implements` targets (`CMP`, `CTR`, `DOM`), `governed_by` (`NFR`, `ADR`), `verified_by` (`VER`), and `.hub/project.yaml` (if present).
5. Check `INDEX.md` reverse links (`affected_by`) for any prior `REV`, open `QST`, or `RFC` targeting this entity.

## Step 2: Evaluate Against the Altitude Rubric

### All Altitudes
- **Glossary alignment:** Terms match `glossary.md` exactly; no conflated nouns.
- **Guardrail compliance:** No conflicts with `active` `NFR`s or `accepted` `ADR`s.
- **Link integrity:** No dependencies on `superseded`, `deprecated`, or `rejected` entities, and no live entity linked (via `parent`, `implements`, `governed_by`, `consumes`, `exposes`, `involves`, `verified_by`) to a `draft`, `in_review`, `blocked`, or `open` one.
- **Link directions:** `FLW` consumes `EXT` only (never `CTR`); an `EXT` does not expose `CTR`s—a contract owned by an external system uses `CTR.parent: [EXT-XXX]` (`CTR.parent` accepts `SYS` or `EXT`).
- **Unresolved ambiguity:** Open questions are tracked as `QST` entities, not hand-waved in prose.

### 10,000' Context (`SYS`, `ACT`, `EXT`, `FLW`)
- Clear in-scope vs. out-of-scope boundaries; no premature implementation or tech-stack details.
- Every `FLW` names its participating actors (`involves`) and trust boundaries for sensitive data.
- Every `EXT` documents operational constraints (rate limits, SLAs) and degradation behavior.

### 1,000' Logical (`CMP`, `CTR`, `DOM`)
- Single clear owner per `DOM` (`parent: [CMP-XXX]` or `SYS-001`); no overlapping component ownership.
- Every `CTR` defines request/response schemas, auth, error codes, retryability, and versioning.
- Every `DOM` pairs logical attributes and business invariants with a complete Mermaid state machine and transition guard conditions.
- Failure modes and retry/fallback policies are explicit on every `CMP`.
- When `.hub/project.yaml` exists, verify `CMP` declares the right `repos` aliases.

### Ground Level Execution (`EPC`, `STR`, `VER`)
- **AI-executability:** A coding agent can implement the `STR` without guessing file paths, contract mappings, or error codes. In multi-repo hubs (`.hub/project.yaml`), verify `repos` aliases are declared and consistent with the parent `EPC`, and **Target Files / Modules** use `<repo-alias>:path/to/file`.
- **Atomic scope:** `STR` is tightly scoped (ideally 1–3 files/modules) with explicit In Scope / Out of Scope lists.
- **Deterministic verification:** `STR` links to a `VER` harness (or exact test commands), lists concrete edge cases, and (in multi-repo hubs) specifies which repo runs each verification command.

## Step 3: Determine Verdict & Lifecycle Status
- **`verdict: approved`** — Zero blockers; minor suggestions only. Set `status: resolved`.
- **`verdict: changes_requested`** — One or more blockers or material gaps must be fixed before the target moves to `approved`/`ready`. Set `status: open`.
- **`verdict: blocked`** — Cannot complete review due to an unanswered architectural question or missing upstream design. Set `status: open` and recommend opening a `QST`.

*Remember: `validate.py` (`blocking_reviews`) keeps every `affects` target from being `approved`, `ready`, `active`, `in_progress`, `done`, or `accepted` while an `open` review has `verdict: changes_requested` or `blocked`. Conversely, an `approved` or `ready` design entity with no `resolved` `REV` (`verdict: approved`) is a warning that `make validate-strict` turns into an error.*

## Step 4: Scaffold & Write the Review
1. Run `make new` to scaffold the review and auto-update `INDEX.md`:

   ```bash
   make new TYPE=rev TITLE="Review <TARGET-ID> Pass <N>" OWNER="<@owner>" TARGET="<TARGET-ID>"
   ```

   `make new` sets `affects: [<TARGET-ID>]`, takes the review's `altitude` from the target (pass `ALTITUDE=<altitude>` to override), and validates the frontmatter before writing.

2. Edit the generated `REV-XXX` file (it follows `.hub/templates/review.md`):
   - Keep `altitude` equal to the target's altitude; a mismatch is a validation warning.
   - In **Review Summary**, state the pass number and a 2–3 sentence assessment.
   - Set `status` (`open` or `resolved`) and `verdict` (`approved`, `changes_requested`, or `blocked`) in frontmatter only—do **not** repeat Target, Status, or Verdict in the body.
   - Populate **Blockers (`[B1]`)**, **Gaps & Inconsistencies (`[G1]`)**, **Suggestions (`[S1]`)**, and the **Resolution Log**.
   - Link any `QST` or `ADR` this review spawned via `informed_by: [QST-XXX, ADR-XXX]` (alongside any `SPK`, `RFC`, or `ASM`).
   - A `REV` has no `supersedes`. For a later pass, create a new `REV` and close the old one as `resolved`.
   - Never silently edit an `approved` target document during a review: propose changes via a `QST` or an `RFC` with `affects: [<TARGET-ID>]`. `make check-diff` fails on in-place edits to `approved`, `active`, or `accepted` entities.

## Step 5: Verify
Run full repository checks before finishing:

```bash
make check             # schema, validation, index freshness, Markdown lint, all tests
make validate-strict   # optional: also fail on warnings (e.g. a live entity with no approving REV)
```
