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
5. Check `INDEX.md` reverse links (`affected_by`) for any prior `REV`, open `QST`, or `RFC` targeting this entity. Then load the `resolved` upstream `REV`s that may hold deferred items for it (find them by `type`, `altitude`, `status`, and `affects` in `.hub/graph.json` or `INDEX.md`):
   - **`context` target:** every `resolved` `foundation`-altitude `REV`, including those affecting its `governed_by` `NFR`s.
   - **`logical` target:** those affecting its `parent`, plus every `resolved` `context`-altitude `REV` (on `SYS-001`, `ACT`, `EXT`, or `FLW`).
   - **`execution` target:** those affecting its parent `EPC` and its `implements` targets (`CMP`, `CTR`, `DOM`). A `VER` has no `implements` link, so for a `VER` load those affecting the parent `EPC`'s `implements` targets and any entity that links to the `VER` via `verified_by`.

   Collect each **Deferred to Lower Altitude** item (`[D#]`) assigned to the target's ID, or to the target's entity type *and* within this entity's scope, so deferred questions reach the altitude that owns them instead of being lost. Skip items clearly scoped to a sibling entity (for example, a `DOM`-typed item about another aggregate) and items another resolved `REV` already logs as `Answered`. Step 4 records each one in the new review as answered or still open.

## Step 2: Evaluate Against the Altitude Rubric

### All Altitudes
- **Glossary alignment:** Terms match `glossary.md` exactly; no conflated nouns.
- **Guardrail compliance:** No conflicts with `active` `NFR`s or `accepted` `ADR`s.
- **Link integrity:** No dependencies on `superseded`, `deprecated`, or `rejected` entities, and no live entity linked (via `parent`, `implements`, `governed_by`, `consumes`, `exposes`, `involves`, `verified_by`) to a `draft`, `in_review`, `blocked`, or `open` one.
- **Link directions:** `FLW` consumes `EXT` only (never `CTR`); an `EXT` does not expose `CTR`s—a contract owned by an external system uses `CTR.parent: [EXT-XXX]` (`CTR.parent` accepts `SYS` or `EXT`).
- **Unresolved ambiguity:** Open questions **owned by this altitude** are tracked as `QST` entities, not hand-waved in prose. Questions owned by a lower altitude go under **Deferred to Lower Altitude** (see the Altitude Filter below); leaving them open here is expected. Questions owned by a **higher** altitude (for example, a `logical` review that finds a missing `SYS-001` boundary or `NFR` threshold) are never decided here: open a `QST` or `RFC` that `affects` the upstream entity, and set `verdict: blocked` if the gap prevents completing the review.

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

### Altitude Filter for Findings
The rubric above says what a *document* at each altitude should contain. Apply the same test to your *own findings*. Before recording a candidate finding, decide which altitude owns its answer, using the table below for every target altitude:

- **Keep** the finding at the target's altitude if its answer falls in that altitude's *belongs here* column, or if it flags a contradiction with a document at this altitude or above.
- **Defer** it only when the altitude that owns the answer is **strictly below** the target's altitude. Record it under **Deferred to Lower Altitude** (`[D#]`) instead of Blockers, Gaps, or Suggestions, naming the entity type (and ID, if known; prefer the ID) that must answer it. Do **not** propose an answer for it, and do not ask the author to write one into the target document.
- **Defer one hop at a time.** A `[D#]` names an entity at the **immediately lower** altitude (`foundation` → `context`, `context` → `logical`, `logical` → `execution`), even when the final answer lies further down. That entity's review answers it or passes it on as its own `[D#]` (Step 4), so no deferred item skips a review. For example, a UI detail or test case raised in a `context` review is deferred to the owning `CMP`, `CTR`, or `DOM`, not straight to a `STR` or `VER`.
- **Escalate** it when a higher altitude owns the answer (see **Unresolved ambiguity** above).

| Target altitude | Typical findings that belong here | Typical findings to defer |
| :--- | :--- | :--- |
| `foundation` | Measurable thresholds, term definitions | Per-entity behavior, edge-case rules |
| `context` | Actor capabilities, trust boundaries, scope, cross-flow contradictions, actor-visible outcomes of flows, destructive actions, or failure paths | Data invariants, state transitions, UI details, search/query semantics, setting precedence |
| `logical` | Invariants, state machines, validation rules, contract schemas/errors and query semantics, failure & retry policy | File paths, test cases, story slicing |
| `execution` | File/module targets, test commands, edge-case tests | — (nothing lies below execution) |

**`foundation` and `context` reviews** cause the most altitude drift, so apply this sharper test there. Keep a finding only if resolving it would change one of:

- **Scope or boundaries** (in/out of scope, actors, external systems);
- **An actor's capabilities or permissions**, a **trust boundary** for sensitive data, or an **actor-visible outcome** of a flow, destructive action, or failure path (for example, whether deleting a resource destroys another actor's content);
- **A measurable guardrail** (an `NFR` threshold) or the meaning of a **glossary** term;
- **A contradiction** between documents at this altitude or above.

A data invariant, state transition, validation rule, UI behavior, ordering/precedence between settings, or interface/query semantics belongs to a lower altitude. In a `context` review, defer it to the owning `CMP`, `CTR`, or `DOM`. In a `foundation` review, defer it to the context entity (`SYS-001`, `ACT`, `EXT`, or `FLW`) whose behavior it describes.

For example, a `context` review of a catalog keeps "a guest deletes their own review: which flow step handles it?" (an actor capability already granted in an `ACT`) and "deleting a cocktail: what happens to its guest reviews?" (a destructive action that removes another actor's content) as Gaps. It defers "a hero photo is deleted while other photos remain: is another one promoted?" to a `DOM` invariant and "how does brand-name search match?" to a `CTR` behavior.

## Step 3: Determine Verdict & Lifecycle Status
- **`verdict: approved`** — Zero blockers; minor suggestions and deferred items only. Set `status: resolved`.
- **`verdict: changes_requested`** — One or more blockers or material gaps must be fixed before the target moves to `approved`/`ready`. Set `status: open`.
- **`verdict: blocked`** — Cannot complete review due to an unanswered architectural question or missing upstream design. Set `status: open` and recommend opening a `QST`.

**Deferred items never affect the verdict.** `[D#]` items never count toward `changes_requested` or `blocked`: a review whose only open items are deferred can be `verdict: approved` with `status: resolved`. An upstream `[D#]` item carried into this review (Step 1, item 5) that is still unanswered *and* owned by this altitude is a real finding here: raise it as a `[G#]` (or `[B#]`) and let it count.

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
   - Populate **Blockers (`[B1]`)**, **Gaps & Inconsistencies (`[G1]`)**, **Suggestions (`[S1]`)**, **Deferred to Lower Altitude (`[D1]`)**, and the **Resolution Log**. Apply the Altitude Filter before placing any finding: Gaps hold only what must be resolved *at this altitude*.
   - Fill in the **Resolution Log** with one row per finding, using these statuses:

     | Rows | Statuses |
     | :--- | :--- |
     | `B#`, `G#`, `S#` | `Open`, `Fixed`, `Accepted`, `Postponed`, `Won't Fix` |
     | `D#` | `Deferred`, naming the entity that must answer it in Notes (for example, `` `DOM-001` `` or `` `DOM` (Invoice domain model) ``) |
     | Upstream items from Step 1, item 5, keyed by source review (for example, `REV-001 D1`) | `Answered` (Notes: where the target answers it), `Open` (Notes: the `[G#]` or `[B#]` raised for it here; change it to `Answered` once that finding is `Fixed`), or `Deferred` (Notes: the new `[D#]` that passes it further down) |
   - If nothing is deferred, delete the **Deferred to Lower Altitude** section and its placeholder `D1` Resolution Log row.
   - Link any `QST` or `ADR` this review spawned via `informed_by: [QST-XXX, ADR-XXX]` (alongside any `SPK`, `RFC`, or `ASM`).
   - A `REV` has no `supersedes`. For a later pass, create a new `REV` and close the old one as `resolved`.
   - Never silently edit an `approved` target document during a review: propose changes via a `QST` or an `RFC` with `affects: [<TARGET-ID>]`. `make check-diff` fails on in-place edits to `approved`, `active`, or `accepted` entities.

## Step 5: Verify
Run full repository checks before finishing:

```bash
make check             # schema, validation, index freshness, Markdown lint, all tests
make validate-strict   # optional: also fail on warnings (e.g. a live entity with no approving REV)
```
