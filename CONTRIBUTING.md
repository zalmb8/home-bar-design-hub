# Contributing to the Project Design Hub

This guide covers the human-in-the-loop workflow for authoring designs, running advisory reviews, resolving questions, retiring outdated documents, and merging parallel branches. `AGENTS.md` holds the full status and link rules; every rule below is enforced by `scripts/validate.py` unless it says otherwise.

## Setup

```bash
make setup   # creates .venv; installs requirements-dev.lock (--require-hashes) on Python 3.12+, else requirements-dev.txt
make help    # lists every target and its variables
```

Optional: `pip install pre-commit && pre-commit install` runs the hooks in `.pre-commit-config.yaml` (schema freshness, validation, index freshness, and markdownlint for both root `design/` and `examples/billing-mvp/`) on each commit.

## Core Principles

1. **Design top-down:** Establish `01-context/` (`SYS`, `ACT`, `EXT`, `FLW`) before partitioning `02-logical/` (`CMP`, `CTR`, `DOM`), and approve logical designs before generating `03-execution/` (`EPC`, `STR`, `VER`). CI enforces this (`upstream_must_be_live`): an `approved`, `ready`, `active`, `in_progress`, `done`, or `accepted` entity fails validation if anything it links to via `parent`, `implements`, `governed_by`, `consumes`, `exposes`, `involves`, or `verified_by` is still `draft`, `in_review`, `blocked`, or `open`.
2. **Frontmatter is the single source of truth:** Never duplicate `Target`, `Verdict`, or `Status` in the Markdown body.
3. **One-way links only:** Store links on the owning side (see the link table in `AGENTS.md`). Never maintain bidirectional links by hand—tooling computes reverse lookups.
4. **Protect approved designs:** Do not silently edit an `approved`, `active`, or `accepted` document to work around an execution-level ambiguity. Open a `QST`, an `RFC` (it may `affects` the target), or a `REV` instead. `make check-diff` enforces this on every PR (see below).

---

## Authoring Entities

- **Always start from a template:** Use `make new TYPE=<type> TITLE="..."` (or copy from `.hub/templates/`). Optional variables: `OWNER=`, `PARENT=`, `TARGET=` (sets `affects`), `IMPLEMENTS=` (comma-separated), and `ALTITUDE=` (governance types only; by default it is taken from `TARGET`).
- **`make new` is safe to rerun:** it picks one past the highest ID ever used for the prefix (checking both `design/` and `.hub/counters.json`, and advancing `.hub/counters.json` so deleted IDs are never reused), validates the rendered frontmatter against `.hub/schema.json` before writing, and refreshes `INDEX.md` and `.hub/graph.json`.
- **Required links:** `parent` (exactly 1) on `ACT`, `EXT`, `FLW`, `CMP`, `CTR`, `DOM`, `STR`, `VER`; `implements` on `EPC` and `STR`; `affects` on `REV`, `QST`, `ASM`.
- **Link directions changed from older docs:** `FLW` consumes `EXT` only (never `CTR`); `EXT` does not expose `CTR` (the `CTR` uses `parent: [EXT-XXX]`); `CTR.parent` may be `SYS` or `EXT`.
- **Real owners:** Replace the template's `@handle` placeholder before an entity goes live; validation rejects it on live entities.
- **Quote titles in YAML:** Keep `title: "..."` double-quoted and escape internal `"` and `\` so colons, `@`, and `#` do not break YAML parsing.
- **No empty link arrays:** Omit unused link keys or leave them commented out. Do not leave `parent: []` in frontmatter.
- **Formatting:** Follow `.markdownlint.json` (no trailing spaces / `MD009`). `make lint` runs `markdownlint-cli2` like CI, or a built-in `MD009`/`MD047` fallback when it is not installed.

---

## Connecting External Code Repositories

A design hub can live in its own repository separate from the code repository (or repositories) it governs—no monorepo is required:

1. **Declare repos in `.hub/project.yaml`:** Copy `.hub/templates/project.yaml` to `.hub/project.yaml` and register each implementation repo under `repos:` with a lowercase-hyphenated alias (`^[a-z0-9][a-z0-9-]*$`), a required `url`, and optional `default_branch` and `description`. Leave `.hub/project.yaml` absent for hubs that do not need repo linking.
2. **Tag entities with `repos:`:** Add optional `repos: [<alias>, ...]` frontmatter to `CMP`, `EPC`, `STR`, and `VER` entities to map design and execution work to the repo(s) it touches.
3. **Qualify paths and test commands:** In multi-repo hubs, write `STR` **Target Files / Modules** as `<repo-alias>:path/to/file` (e.g., `billing-api:src/invoices/handler.py`) and state which repo runs each command in `VER` **Harness & Execution Command**. In single-repo hubs, omit `repos:` and use plain relative paths (`src/...`).
4. **Validation & graph output:** `scripts/validate.py` validates `.hub/project.yaml` against `.hub/project.schema.json`, requires every `repos:` alias on an entity to be declared in `.hub/project.yaml` (`repos_must_be_declared`), and warns if a child `STR`/`VER` declares a repo not listed on its parent `EPC` (`child_repos_within_epic`). `scripts/build_index.py` surfaces entity `repos` and top-level `project`/`repos` metadata in `.hub/graph.json` whenever `.hub/project.yaml` is present.

---

## Advisory Review Loop (`REV`)

Every design tier (`context`, `logical`, `execution`) should pass an advisory review before moving to `approved` or `ready`:

1. Create a `REV` targeting the design entity (or an `RFC` or `ADR`): `make new TYPE=rev TITLE="Review CMP-001 Pass 1" TARGET=CMP-001`. Its `altitude` is taken from the target.
2. Record findings in the body under **Blockers**, **Gaps & Inconsistencies**, and **Suggestions**, and set `verdict` in frontmatter (`approved` | `changes_requested` | `blocked`). Link any `QST` or `ADR` the review spawned via `informed_by`.
   - **Altitude filter:** A valid question whose answer belongs to a lower altitude (a data invariant, state transition, validation rule, UI behavior, setting precedence, or interface/query semantics raised against a `context` or `foundation` entity, for example) goes under **Deferred to Lower Altitude** (`[D#]`), naming the entity type one altitude down that must answer it (from `context`, a `CMP`, `CTR`, or `DOM`). Deferred items never affect the verdict, and the later review of that lower-altitude entity carries them forward (`skills/advisory-review.md`).
3. Keep `status: open` while findings remain unaddressed.
   - **CI Gate (`blocking_reviews`):** Any `REV` with `status: open` and `verdict: changes_requested` or `blocked` keeps its `affects` targets from being `approved`, `ready`, `active`, `in_progress`, `done`, or `accepted`.
4. Once all blockers are resolved (or spun off into `QST`/`ADR` items), set the review's `status: resolved`.
   - **Warning (`approved_requires_review`):** An `approved` or `ready` design entity without a `resolved` `REV` with `verdict: approved` is reported as a warning. `make validate-strict` makes it an error.

A `REV` closes as `resolved`; it has no `supersedes`. Start a new pass with a new `REV`.

---

## Handling Questions (`QST`) & Blockers

- **Raising a question:** Create a `QST` (`status: open`) pointing to the impacted design node, `RFC`, or `ADR` via `links.affects`. An `open` `QST` against an already-live entity is reported as a warning.
- **Blocking work:** If a design node or story cannot proceed, add `blocked_by: [QST-XXX]` (or `SPK-XXX`). For `epc`, `str`, and `ver`, also set `status: blocked`; other types have no `blocked` status.
- **Resolving a question:** Create the answering `ADR`, `SPK`, or `RFC` with `links.answers: [QST-XXX]`, then set the `QST` to `status: resolved`.
  - **CI Gate:** A `resolved` `QST` must have at least one answering `ADR`/`SPK`/`RFC` whose status is `accepted` or `resolved`.
- **Clearing blockers:** Leave `blocked_by` in place for audit history. An entity cannot be `approved`, `ready`, `in_progress`, `done`, `active`, or `accepted` while any `blocked_by` target is not yet closed (`resolved`, `accepted`, `superseded`, `deprecated`, or `rejected`).
- **Finishing an epic:** An `EPC` cannot be `done` while a non-retired child `STR` is not `done` or a non-retired child `VER` is `draft`, `in_review`, or `blocked`.

---

## Retiring & Superseding Entities

When replacing an `approved`, `active`, or `accepted` entity:

1. Create the new entity of the **same type** with `links.supersedes: <OLD-ID>`.
2. Retire the old entity using its type's retirement status:
   - **`nfr`:** set `status: deprecated`
   - **`rev`:** close as `status: resolved` (reviews have no `supersedes`)
   - **All other types** (`act`, `ext`, `flw`, `cmp`, `ctr`, `dom`, `epc`, `str`, `ver`, `qst`, `spk`, `rfc`, `adr`, `asm`): set `status: superseded`
   - **`sys`:** never retired. `SYS-001` is a singleton, so revise it in place.
3. Update any live downstream docs that still depend on the retired ID: an `approved`, `ready`, `active`, or `in_progress` entity cannot depend on an inactive one (`done` entities are exempt as history).

To retire an entity **with no replacement**, set `status: deprecated` (available on every type except `sys` and `rev`).

Validation keeps supersession consistent both ways: a live successor requires its `supersedes` target to be `superseded` or `deprecated`; a `superseded` entity needs exactly one successor, and that successor cannot be `rejected`.

---

## Protected-Design Diff Guard

`make check-diff` (`scripts/check_diff.py --base main`) compares your branch with the base and fails when an entity that is `approved`, `active`, or `accepted` on the base (at the merge-base or the base tip) is edited, renamed, or deleted in place. A protected `CTR`'s OpenAPI/AsyncAPI file is guarded with it. Allowed without override:

- revising `SYS-001`;
- a clean retirement: only `status` (to `superseded` or `deprecated`) and `updated` change.

CI runs it on every pull request. For an intentional, authorized edit add the `allow-approved-edit` label to the PR (locally: `make check-diff ALLOW=1`, or `DESIGN_HUB_ALLOW_APPROVED_EDIT=1`).

---

## Parallel Branches & Merge Conflicts

IDs are allocated sequentially, so two branches created at the same time can both claim, say, `CMP-002`.

- **ID collision across parallel branches:** Once the other branch has merged, renumber yours **before** merging:

  ```bash
  git fetch origin                                  # see which IDs main now holds
  make renumber OLD=CMP-002 NEW=CMP-003 DRY_RUN=1   # preview, still on your branch
  make renumber OLD=CMP-002 NEW=CMP-003
  git add -A design INDEX.md .hub/graph.json .hub/counters.json && git commit -m "Renumber CMP-002 to CMP-003"
  git merge origin/main                             # resolve INDEX.md as below if needed
  make check
  ```

  `renumber.py` renames the file (and a `CTR`'s spec file), rewrites every whole-token reference under `design/`, advances `.hub/counters.json`, and regenerates the index. It refuses `SYS-001`, a type change, a `NEW` that is taken or at/below `.hub/counters.json`'s high-water mark, and an `OLD` held by two files—so if both `CMP-002` files already sit side by side after a merge, rename yours to the next free ID by hand first, then run `make index` and `make check`. Pick `NEW` as one past the highest ID used on either branch.
- **Generated index & counter merge conflicts:** `INDEX.md`, `.hub/graph.json`, and `.hub/counters.json` (along with their counterparts under `examples/*/`) are marked `linguist-generated=true` in `.gitattributes`. Never hand-merge `INDEX.md` or `.hub/graph.json`:

  ```bash
  git checkout --ours INDEX.md .hub/graph.json && make index
  ```

  If `examples/billing-mvp/` is updated or its generated index conflicts, rebuild it against the root schema:

  ```bash
  python3 scripts/build_index.py --root examples/billing-mvp --schema .hub/schema.json
  ```

  If `.hub/counters.json` (or `examples/billing-mvp/.hub/counters.json`) conflicts, keep the larger integer for each prefix.

---

## Pull Request Checklist

Before opening a PR that modifies `design/` or `examples/billing-mvp/`:

- [ ] `make check` passes (schema freshness, validation, index freshness, Markdown lint, and all seven test suites, covering both root `design/` and `examples/billing-mvp/`). CI runs the same command.
- [ ] `make check-diff` passes, or the PR carries the `allow-approved-edit` label with a reason.
- [ ] `INDEX.md` and `.hub/graph.json` are up to date (`make index`; `make new` and `make renumber` refresh them automatically; for `examples/billing-mvp/`, run `python3 scripts/build_index.py --root examples/billing-mvp --schema .hub/schema.json`).
- [ ] Any `approved` or `ready` entity has no open `changes_requested` or `blocked` `REV` pointing to it, and ideally a `resolved` `REV` with `verdict: approved` (`make validate-strict`).
- [ ] Any `resolved` `QST` has an `accepted` or `resolved` `ADR`, `SPK`, or `RFC` linked via `answers`.
