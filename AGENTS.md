# AGENTS.md — Project Design Hub Operating Manual

> **DEPRECATED / ARCHIVED:** This design hub is archived read-only. Active documentation now lives in [`zalmb8/home-bar/docs/`](https://github.com/zalmb8/home-bar/tree/main/docs) and ongoing work is tracked via GitHub Issues and `wave-orchestrator`. Do **not** use `epic-orchestrator` or edit this repository.

This repository is a **Docs-as-Code, Spec-Driven Development (SDD)** design hub. Read this file first before reading, reviewing, or modifying anything under `design/`.

---

## 1. Repository Altitude Map

Design documents are organized top-down by altitude. Higher altitudes constrain lower altitudes.

| Directory | Altitude | Entity Types (`type`) | Purpose |
| :--- | :--- | :--- | :--- |
| `design/00-foundations/` | `foundation` | `nfr` (+ `glossary.md`) | Repo-wide ubiquitous language and non-functional guardrails. |
| `design/01-context/` | `context` | `sys`, `act`, `ext`, `flw` (+ `conceptual-domain.md`) | 10,000' view: system purpose, boundaries, actors, external systems, macro flows. |
| `design/02-logical/` | `logical` | `cmp`, `ctr`, `dom` | 1,000' view: components, tech stack, interfaces/contracts, logical data models & state machines. |
| `design/03-execution/` | `execution` | `epc`, `str`, `ver` | Ground level: epics, AI-executable story specs, deterministic verification harnesses. |
| `design/governance/` | *(any)* | `qst`, `spk`, `rfc`, `adr`, `asm`, `rev` | Cross-cutting questions, research spikes, proposals, decisions, assumptions, and advisory reviews. |

*Note: `glossary.md` and `conceptual-domain.md` are prose anchors with no ID or frontmatter. `SYS-001` (`design/01-context/system-context.md`) is a singleton. Root `design/` is the clean project hub skeleton; the complete worked Billing MVP reference lives under `examples/billing-mvp/`. "Design entity" below means `NFR`, `SYS`, `ACT`, `EXT`, `FLW`, `CMP`, `CTR`, `DOM`, `EPC`, `STR`, or `VER`.*

---

## 2. Source-of-Truth & Status Rules

Never treat unapproved or obsolete documents as authoritative truth.

| Layer / Type | Authoritative Truth | Work in Progress | Do Not Use as Truth |
| :--- | :--- | :--- | :--- |
| **Foundations (`nfr`)** | `active` | `draft`, `in_review` | `deprecated` |
| **System Context (`sys`)** | `approved` | `draft`, `in_review` | — |
| **Context & Logical (`act`, `ext`, `flw`, `cmp`, `ctr`, `dom`)** | `approved` | `draft`, `in_review` | `superseded`, `deprecated` |
| **Execution (`epc`, `str`, `ver`)** | `ready`, `in_progress`, `done` | `draft`, `in_review`, `blocked` | `superseded`, `deprecated` |
| **Governance (`spk`, `rfc`, `adr`, `asm`)** | `accepted`, `resolved` | `open`, `in_review` | `rejected`, `superseded`, `deprecated` |
| **Questions (`qst`)** | `resolved` | `open` | `superseded`, `deprecated` |
| **Reviews (`rev`)** | `resolved` | `open` | — |

`scripts/validate.py` (`make validate`) enforces these status rules across files. Every rule is listed in `x-hub.graph_rules` of `.hub/schema.json`.

* **Blocking Reviews (`blocking_reviews`):** Any `REV` with `status: open` and `verdict: changes_requested` or `blocked` keeps each `links.affects` target from being `approved`, `ready`, `active`, `in_progress`, `done`, or `accepted`.
* **Advisory Review Expected (`approved_requires_review`):** An `approved` or `ready` design entity with no `resolved` `REV` (`verdict: approved`) affecting it is a **warning**. `make validate-strict` (`scripts/validate.py --strict`) turns every warning into an error.
* **Top-Down Approval (`upstream_must_be_live`):** An `approved`, `ready`, `active`, `in_progress`, `done`, or `accepted` entity cannot link via `parent`, `implements`, `governed_by`, `consumes`, `exposes`, `involves`, or `verified_by` to an entity that is still `draft`, `in_review`, `blocked`, or `open`. Approve upstream first (e.g., `SYS-001` before `CMP-001`, `CMP-001` before an `EPC` that implements it).
* **No Dependency on Inactive (`no_dependency_on_inactive`):** An `approved`, `ready`, `active`, or `in_progress` entity cannot depend (same links as above) on a retired or `rejected` entity. `done` is exempt: it is a historical record. Any other link to an inactive entity is a warning.
* **Blocked Work (`unresolved_blockers`):** An entity cannot be `approved`, `ready`, `in_progress`, `done`, `active`, or `accepted` while any `blocked_by` target is not yet closed (`resolved`, `accepted`, `superseded`, `deprecated`, or `rejected`). A `str` must not be executed while its `status` is `blocked` or any blocker is open. Keep `blocked_by` links after the blocker closes; they are history, not an active block.
* **Resolved Questions (`resolved_question_requires_inbound`):** A `resolved` `QST` needs an answering `ADR`, `SPK`, or `RFC` (`links.answers`) whose status is `accepted` or `resolved`.
* **Epic Completion (`epic_done_requires_children_done`):** An `EPC` cannot be `done` while a non-retired child `STR` is not `done`, or a non-retired child `VER` is `draft`, `in_review`, or `blocked`.
* **Real Owners (`disallow_placeholder_owner`):** A live entity must name a real owner; the template placeholder `@handle` is rejected.
* **External Repo Registry (`repos_must_be_declared`, `child_repos_within_epic`):** When `.hub/project.yaml` exists, it is validated against `.hub/project.schema.json`. Any `CMP`, `EPC`, `STR`, or `VER` declaring frontmatter `repos: [...]` must reference aliases defined under `repos` in `.hub/project.yaml` (error if `.hub/project.yaml` is missing or an alias is unknown). When both an active `EPC` and an active child `STR` or `VER` declare `repos`, any repo on the child not listed on the parent `EPC` is a warning (retired entities are exempt).
* **Graph Integrity:** Link targets must exist; no self links; no `parent`, `supersedes`, or `informed_by` cycles; a `CMP` cannot both expose and consume the same `CTR`. An `open` `QST`/`ASM` affecting a live entity, and a `REV` whose `altitude` differs from its target's, are warnings.
* **Retired Entities:** `superseded` retires an entity in favour of a successor; `deprecated` retires it with no replacement (available on every type except `sys` and `rev`). `rev` closes as `resolved`. `SYS-001` is never retired; revise it in place.
* **Supersession Consistency:** A live entity with `supersedes: OLD` requires `OLD` to be `superseded` or `deprecated`; a `superseded` entity needs exactly one successor pointing at it, and that successor cannot be `rejected`.

---

## 3. Context Loading Protocol (Token Efficiency)

Do **not** scan or read the entire `design/` tree. Navigate by ID and typed links:

1. **Start at `INDEX.md`** (or `.hub/graph.json`) to resolve any ID to its file path, current status, links, and reverse links.
2. **Always load `design/00-foundations/glossary.md`** when authoring or executing specs so terminology stays exact.
3. **When executing a Story (`STR-XXX`), load only:**
   * The `STR` file itself
   * `.hub/project.yaml` (or top-level `repos` in `.hub/graph.json`), if present, to resolve `repos` aliases and `<repo-alias>:path/to/file` targets to external repository URLs and default branches
   * Its `parent` epic (`EPC`)
   * Its `verified_by` (`VER`) harness(es)
   * Its `implements` targets (`CMP`, `CTR`, `DOM`)
   * Its `governed_by` constraints (`NFR`, `ADR`)
   * Any `informed_by` references (`SPK`, `RFC`, `ASM`) if needed for rationale
4. **When running an Advisory Review (`REV-XXX`), load:**
   * The target entity
   * Its `parent` and `00-foundations/` guardrails (`NFR`, `glossary.md`)
   * Any directly linked `CTR`, `DOM`, or `ADR` files
   * Upstream `resolved` `REV`s, to carry their **Deferred to Lower Altitude** (`[D#]`) items into the new review: for a `context` target, every `foundation` `REV`; for a `logical` target, those affecting its `parent` plus every `context` `REV`; for an `execution` target, those affecting its parent `EPC` and `implements` targets (for a `VER`, the `EPC`'s `implements` targets and any entity linking to it via `verified_by`)

---

## 4. Frontmatter & One-Way Linking Rules

All 17 entity types are validated against `.hub/schema.json`, and optional `.hub/project.yaml` is validated against `.hub/project.schema.json`; both schemas are generated by `scripts/gen_schema.py` (edit the script, never the JSON). Follow these rules strictly:

* **Required fields:** `id`, `type`, `title`, `altitude`, `status`, `owner` (`@handle` or `@org/team`), `updated` (`YYYY-MM-DD`, a real calendar date). `REV` also requires `verdict`.
* **External code repositories (optional):** An independent design hub maps short lowercase-hyphenated aliases (`^[a-z0-9][a-z0-9-]*$`) to external implementation repo URLs in `.hub/project.yaml` (starter template: `.hub/templates/project.yaml`). `CMP`, `EPC`, `STR`, and `VER` entities may declare `repos: [<alias>, ...]` in frontmatter (non-empty, unique aliases declared in `.hub/project.yaml`). In multi-repo hubs, qualify `STR` target paths as `<repo-alias>:path/to/file` and state which repo alias runs each `VER` command; in single-repo hubs without `.hub/project.yaml`, omit `repos` and use plain relative paths (`src/...`). `.hub/graph.json` surfaces `repos` on entity nodes and top-level `project`/`repos` metadata when `.hub/project.yaml` exists.
* **IDs & filenames:** IDs are `<PREFIX>-<NNN>` and are never reused. Files are named `<ID>-<lowercase-hyphenated-slug>.md` in their type's folder (`SYS-001` lives at `design/01-context/system-context.md`).
* **Quoted titles:** Always wrap `title` in double quotes (`title: "My Title"`) and escape internal `"` and `\` so colons, `@`, and `#` never break YAML parsing.
* **No empty link arrays:** Omit unused link keys (or leave them commented out). Never write `parent: []`. An empty `links:` block (`null`) is valid only for types with no required links.
* **Required links:** `parent` (exactly 1) on `ACT`, `EXT`, `FLW`, `CMP`, `CTR`, `DOM`, `STR`, `VER`; `implements` on `EPC` and `STR`; `affects` on `REV`, `QST`, `ASM`; `blocked_by` whenever `status: blocked`.
* **No duplicated metadata in the body:** Frontmatter is the single source of truth. Do not repeat `Target`, `Verdict`, or `Status` in the Markdown body.
* **One-way links only:** Never maintain bidirectional links by hand. Reverse lookups are generated by `scripts/build_index.py`.

### Allowed Link Directions

| Link Key | Allowed From → To | Notes |
| :--- | :--- | :--- |
| `parent` | `ACT`/`EXT`/`FLW` → `SYS`; `CTR` → `SYS`/`EXT`; `CMP` → `SYS`/`CMP`; `DOM` → `CMP`/`SYS`; `STR`/`VER` → `EPC` | Exactly 1; required on every source listed. |
| `implements` | `EPC`, `STR` → `CMP`, `CTR`, `DOM` | Required. Maps execution to logical design. |
| `consumes` | `CMP` → `CTR`, `EXT`; `FLW` → `EXT` | A flow never consumes a 1,000' `CTR`. |
| `exposes` | `CMP` → `CTR` | An `EXT`'s contract points up at it with `CTR.parent` instead. |
| `involves` | `FLW` → `ACT` | Actors participating in a flow. |
| `governed_by` | Any design entity → `NFR`, `ADR` | Design nodes own their constraints. |
| `verified_by` | Any design entity (except `VER`) → `VER` | Links to test/acceptance harnesses. |
| `blocked_by` | Design entities, `RFC`, `ADR` → `QST`, `SPK` | Required when `status: blocked`. |
| `informed_by` | Any entity → `SPK`, `RFC`, `ASM`; `REV` also → `QST`, `ADR` | A review may link the questions and decisions it spawned. |
| `affects` | `REV`, `QST` → design entities, `RFC`, `ADR`; `ASM` → design entities; `RFC` → design entities | Required on `REV`, `QST`, `ASM`; optional on `RFC` (attach a change proposal without editing the approved doc). |
| `answers` | `ADR`, `SPK`, `RFC` → `QST` | Required to close a `resolved` `QST`. |
| `supersedes` | Newer → Older (same `type` only) | Single ID; at most one successor per entity. Not on `SYS` or `REV`. `superseded_by` is computed by tooling. |

---

## 5. Authoring & Change Workflow

1. **Scaffold new entities** using `make new TYPE=<type> TITLE="..."` (optional `OWNER=`, `PARENT=`, `TARGET=`, `IMPLEMENTS=`, `ALTITUDE=`). It picks the next ID past both `design/` and `.hub/counters.json` (advancing `.hub/counters.json` so deleted IDs are never reused), validates the frontmatter before writing, and refreshes the index. For governance types, `altitude` comes from `TARGET` unless `ALTITUDE=` is given. Never invent ad-hoc frontmatter.
2. **Protect approved designs:** Never silently edit an `approved`, `active`, or `accepted` document to resolve an ambiguity discovered during execution. Instead:
   * Open a `QST` (`affects: [TARGET]`) and mark the impacted `STR` as `blocked` (`blocked_by: [QST-XXX]`), **or**
   * Open an `RFC` (`affects: [TARGET]`) or `REV` proposing the design change.
   * `make check-diff` (`scripts/check_diff.py`, run on every PR in CI) fails when a protected entity is edited, renamed, or deleted in place. Allowed: revising `SYS-001`, and a clean retirement that changes only `status` (to `superseded` or `deprecated`) and `updated`. An intentional exception needs the `allow-approved-edit` PR label (locally `make check-diff ALLOW=1`).
3. **Superseding & retiring:** When replacing an `approved`, `active`, or `accepted` entity, create a new entity of the same type with `supersedes: <OLD-ID>` and retire the old one as `superseded` (`nfr`: `deprecated`). To retire with no replacement, set `deprecated`. `rev` closes as `resolved` and has no `supersedes`. `SYS-001` is the exception: revise it in place.
4. **Parallel-branch ID collisions:** If another branch already merged the same ID, run `make renumber OLD=CMP-002 NEW=CMP-003` (add `DRY_RUN=1` to preview) on your branch **before** merging. After a bad merge, `renumber.py` refuses an ID held by two files; fix that by hand.
5. **Generated index & counter conflicts:** `INDEX.md`, `.hub/graph.json`, and `.hub/counters.json` are generated (`linguist-generated=true`). On an index conflict run `git checkout --ours INDEX.md .hub/graph.json && make index`; on a `.hub/counters.json` conflict keep the higher number for each prefix.
6. **Formatting:** Follow `.markdownlint.json` (no trailing spaces / `MD009`); `make lint` checks it.

---

## 6. Required Verification Before Finishing

Before committing or handing off any change to `design/`, run (after a one-time `make setup`, or `pip install -r requirements-dev.txt`):

```bash
make validate
make index
```

Do not consider a task complete if `make validate` fails or if `INDEX.md` is out of sync with `design/`. `make check` runs everything CI runs (schema freshness, validation, index freshness, Markdown lint, all tests); CI also runs `make check-diff` on pull requests. `make help` lists every target.
