---
name: story-breakdown
description: Decompose an approved 1,000' logical design (CMP with its CTR and DOM files) into epics (EPC), atomic AI-executable stories (STR), and verification harnesses (VER) under design/03-execution/. Use when asked to break a component down into work, plan execution, or generate stories from a logical design.
---

# Skill: Story Breakdown (`CMP`/`CTR`/`DOM` → `EPC`/`STR`/`VER`)

Decompose an `approved` 1,000' logical design into logically grouped Epics (`EPC`), atomic AI-executable Story specs (`STR`), and deterministic Verification harnesses (`VER`) under `design/03-execution/`.

## Preconditions
- The target `CMP` (and its linked `CTR` and `DOM` files) **must** have `status: approved`.
- No `open` `REV` with `verdict: changes_requested` or `blocked` may target the `CMP`, `CTR`, or `DOM`.
- New execution entities may only reach `ready` once everything they link to via `parent`, `implements`, `governed_by`, or `verified_by` is past `draft`/`in_review`/`blocked`/`open` (`upstream_must_be_live`).
- If a gap or ambiguity is found during breakdown, **stop**—do not edit the `approved` logical doc. Open a `QST` (`make new TYPE=qst ... TARGET=<ID>`) and mark any affected `STR` as `status: blocked` with `blocked_by: [QST-XXX]`.

## Step 1: Load Scoped Context
1. Look up the target `CMP` ID in `INDEX.md` (or `.hub/graph.json`).
2. Read:
   - `design/00-foundations/glossary.md`
   - `.hub/project.yaml` (or top-level `repos` in `.hub/graph.json`), if present, to see declared external repository aliases and URLs
   - The target `CMP` file
   - All `CTR` files in `exposes` and `consumes`
   - All `DOM` files whose `parent` is this `CMP` (found via `children` in `INDEX.md` / `.hub/graph.json`)
   - All `NFR` and `ADR` files in `governed_by`
3. Check `implemented_by` reverse links so you do not duplicate existing `EPC` or `STR` files.

## Step 2: Plan the Decomposition
Group the work before creating files:

1. **Epics (`EPC`):** Group by cohesive vertical slice or milestone (e.g., *Persistence & Domain Model*, *Public API Endpoints*, *Event Consumers & Resilience*).
2. **Stories (`STR`):** Break each epic into atomic, execution-ready units:
   - Target 1–3 files/modules per story.
   - Separate physical schema/migrations, domain state-machine logic, contract handlers, and external integration adapters into distinct stories when combined complexity is high.
   - Every `STR` must have exactly one `parent: [EPC-XXX]` and `implements` pointing to the exact `CMP`, `CTR`, and/or `DOM` it realizes. Both links are required by the schema, as is `implements` on every `EPC` and `parent` on every `VER`.
   - Copy relevant `governed_by` (`NFR`, `ADR`) links onto each `STR` so an execution agent sees its constraints in one hop.
3. **Verification Specs (`VER`):** Create at least one `VER` per epic (or per contract/state machine) with `parent: [EPC-XXX]`, defining exact test commands, golden I/O matrices, and pass criteria. Link stories to it via `verified_by: [VER-XXX]`.

## Step 3: Scaffold Entities with `make new`
Create entities in dependency order so parent IDs exist before children reference them:

```bash
# 1. Create Epic(s), listing every CMP/CTR/DOM the epic realizes
make new TYPE=epc TITLE="<Epic Title>" OWNER="<@handle>" IMPLEMENTS="CMP-XXX,CTR-XXX"

# 2. Create Verification Spec(s) under the Epic
make new TYPE=ver TITLE="<Verification Title>" OWNER="<@handle>" PARENT="EPC-XXX"

# 3. Create Stories under the Epic, naming exactly what each story realizes
make new TYPE=str TITLE="<Story Title>" OWNER="<@handle>" PARENT="EPC-XXX" IMPLEMENTS="CTR-XXX,DOM-XXX"
```

Always pass `IMPLEMENTS=` for `EPC` and `STR`, and `PARENT=` for `STR` and `VER`. Without them, the template's placeholder links (`implements: [CMP-001]`, `parent: [EPC-001]`) stay in place and still validate whenever those IDs exist. `make new` validates the rendered frontmatter against `.hub/schema.json` before writing, so a bad `PARENT=`, `IMPLEMENTS=`, or `OWNER=` fails without leaving a file behind, and it refreshes `INDEX.md` for you.

IDs are sequential and never reused. If a parallel branch merges the same ID first, run `make renumber OLD=STR-004 NEW=STR-005` (add `DRY_RUN=1` to preview) on your branch **before** merging; see `CONTRIBUTING.md`.

## Step 4: Populate Each Spec
- **Frontmatter rules:**
  - Leave newly generated `EPC`, `STR`, and `VER` files in `status: draft`; move them to `in_review` while an advisory review (`skills/advisory-review.md`) is under way, and to `ready` once it resolves with `verdict: approved`.
  - A story that cannot proceed gets `status: blocked` plus `blocked_by: [QST-XXX]` (required with `blocked`).
  - Replace the placeholder owner `@handle` with a real one; it is rejected on live entities.
  - When `.hub/project.yaml` is present, set `repos: [<alias>, ...]` on `EPC`, `STR`, and `VER` using declared aliases, keeping each `STR`/`VER`'s `repos` within its parent `EPC`'s `repos` (`repos_must_be_declared`, `child_repos_within_epic`). Omit `repos` in hubs without `.hub/project.yaml`.
  - Omit unused link keys (no empty `[]` arrays).
  - Keep `title` double-quoted.
- **Story (`STR`) quality bar:**
  - Explicit **In Scope** and **Out of Scope** bullets.
  - Concrete **Target Files / Modules** paths—qualified as `<repo-alias>:path/to/file` in multi-repo hubs (`.hub/project.yaml`), or plain relative paths (`src/...`) in single-repo hubs.
  - Deterministic **Implementation Details** referencing exact field names from `DOM`, exact payloads/status codes from `CTR`, and exact constraints from `NFR`/`ADR`.
  - Checkable **Acceptance Criteria** and an **Edge Cases & Error Handling** table.
  - **Verification** section pointing to the linked `VER-XXX` harness (and in `VER`, naming the repo alias that runs each verification command when using `.hub/project.yaml`).
- **Epic (`EPC`) ordering:** List the exact execution order of child `STR` and `VER` IDs in **Execution Order & Dependencies**.
- **Epic completion (`epic_done_requires_children_done`):** An `EPC` cannot be `done` while any non-retired child `STR` is not `done` or any non-retired child `VER` is `draft`, `in_review`, or `blocked`. Retire abandoned stories as `superseded` or `deprecated` rather than leaving them open.

## Step 5: Verify
Run full repository validation and index checks:

```bash
make index
make check   # schema, validation, index freshness, Markdown lint, all tests
```

Hand off the new `EPC`/`STR`/`VER` IDs for a Ground-Level advisory review before transitioning them from `draft` to `ready`.
