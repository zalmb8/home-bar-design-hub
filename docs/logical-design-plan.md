# Logical Design Plan (`02-logical/`)

> **Status:** Completed & Approved on branch `logical-design` (`ADR-001`–`ADR-004` `accepted`; `.hub/project.yaml` registered for `home-bar-app`; `CMP-001`–`CMP-005`, `CTR-001`–`CTR-007`, and `DOM-001`–`DOM-006` `approved`; `REV-005`–`REV-008` `resolved`; consolidated Pass 2 `REV-009` `resolved` with `verdict: approved`). Ready to open PR to `main` and proceed to `03-execution/`.

## Confirmed Decisions

1. **Tech stack & hosting (`ADR-001`):** Wave 1 worker proposes a concrete stack and personal-tier hosting topology within the `$0–$15/month` `NFR-004` budget for user approval before Wave 2 starts.
2. **External implementation repo (`.hub/project.yaml`):** Home Bar's implementation will live in a separate repository. Phase 0 registers the repo alias in `.hub/project.yaml`, and every `CMP` in `02-logical/` declares `repos: [...]`.
3. **Mixed Orca worker agents:** Use separate agents across authoring (Waves 1–2) and independent advisory review (Wave 3).
4. **Frontend folded into vertical streams:** No separate frontend-only `CMP`. Each vertical stream owns both its server logic and its corresponding UI/client surface, with shared UI shell and API conventions locked in Wave 1 (`ADR-001`, `ADR-004`).

---

## Resolved Prerequisite — Programmatic API and API Client Access (`RFC-001`)

Completed on branch `rfc-programmatic-api` via accepted `RFC-001`, amended foundations (`glossary.md`, `NFR-001`, `NFR-002`, `NFR-004`), updated context (`SYS-001`, `conceptual-domain.md`, `ACT-001`, `ACT-002`, `EXT-001`, `FLW-001`–`FLW-004`), new `ACT-003` (`API Client`) and `FLW-005` (`Access Home Bar via Programmatic API`), and resolved reviews `REV-003` (`foundation`) and `REV-004` (`context`). All six `REV-004` deferred items (`[D1]`–`[D6]`) are mapped into Wave 1 and Wave 2 below alongside `REV-002` `[D1]`–`[D6]`.

---

## Collision-Prevention Protocol (Parallel Orca Worktrees)

To run parallel Orca workers in separate Git worktrees without merge conflicts or ID collisions:

1. **Coordinator Pre-Scaffolds Every Wave:** Before fanning out, the coordinator runs `make new` on the `logical-design` integration branch to create all skeleton files, lock IDs, wire frontmatter links (`parent`, `exposes`, `consumes`, `governed_by`, `repos`), advance `.hub/counters.json`, and run `make index`. Workers branch from this commit—zero ID collisions, no `make renumber` required.
2. **Strict File-Disjoint Ownership:** Each worker edits **only** its assigned Markdown files and **never** runs `make new` or `make index`, nor edits `INDEX.md`, `.hub/graph.json`, `.hub/counters.json`, or `design/00-foundations/glossary.md`.
3. **Per-Worktree Validation:** Because sibling entity skeletons already exist on the base commit, every worker runs `make validate` and `make lint` in its own worktree before committing.
4. **Protected Upstream Docs Stay Read-Only:** Workers never edit `active` or `approved` files in `00-foundations/` or `01-context/`. Upstream gaps or needed glossary terms are reported via `orca orchestration ask` or in `worker_done` for coordinator reconciliation.
5. **≤4 Concurrent Workers Per Wave:** Launch independent `new-child` worktrees together (`orca orchestration worker-start --environment local --worktree new-child --name <stream> --agent <agent> --spec-file <file>`) and wait reactively for `worker_done` / `question` wakes.

---

## Phased Execution Plan

### Phase 0 — Sync, Repo Registry & Wave 1 Pre-Scaffold *(Coordinator)*

1. Fast-forward local `main` to `origin/main` (`git pull --ff-only`) and ensure `.venv` is installed (`make setup`).
2. Create the `logical-design` integration branch from `main`.
3. Create `.hub/project.yaml` from `.hub/templates/project.yaml` with the external Home Bar implementation repository alias, URL, and default branch.
4. Pre-scaffold `ADR-001`–`ADR-004` via `make new`, run `make index && make validate`, and commit the Wave 1 baseline.

### Wave 1 — Cross-Cutting ADRs *(4 Parallel Orca Worktrees)*

Lock technology, security, media, and API conventions before authoring `CMP`/`CTR`/`DOM` entities.

| Worktree (`--name`) | Assigned File | Scope & Upstream Requirements |
| :--- | :--- | :--- |
| `adr-stack-hosting` | `ADR-001` | Proposed tech stack, UI shell framework, compute/DB topology, single-command deploy, itemized `$0–$15/mo` cost estimate, and open-format portable export strategy (`NFR-004`). |
| `adr-auth-sessions` | `ADR-002` | Co-Host bounded max session lifetime & deployment-level sign-out-all (`NFR-001`, `REV-002 G1`), `HttpOnly` Guest Pass cookies, Invite Links (`24h`/`7d`), Rolling QR Tokens (`30–60m`, epoch + display-bound), Pairing Codes (`<=10m`), 30-day display idle expiry, rate limiting, and **API Token auth architecture** (`REV-004 [D1]`, `[D2]`, `[D5]`: max lifetime cap/default TTL/idle expiry, auth header & hashing, optional one-time CLI bootstrap helper, and deployment-level revoke-all kill switch). |
| `adr-media-pipeline` | `ADR-003` | Private blob/file storage, upload validation (`10 MB` cap, MIME/HEIC handling), WebP/AVIF/JPEG derivatives (`<=150 KB` thumbnail, `<=600 KB` display), Home Bar-held Google avatar copies (`REV-002 G5`), and gated `Cache-Control: private` delivery for browser, display, and `API Client` callers (`NFR-002`, `REV-004 [D2]`). |
| `adr-api-sync` | `ADR-004` | Shared HTTP API conventions/versioning, OpenAPI/schema ergonomics, pagination/filtering, media upload encoding, Invite Link TTL validation (`REV-004 [D4]`), standard JSON error envelope & machine-readable error codes (including revoked display session vs. scope violation for `REV-002 [D5]`), per-token/IP rate-limit quotas & `last_used` write-amplification strategy (`REV-004 [D3]`), retryability/idempotency, and Promotion Mode `<=60s` check-in + 12h offline cache mechanism (`NFR-003`). |

**Wave 1 Gate:** Merge all 4 branches into `logical-design` → review proposed stack and decisions with user → move `ADR-001`–`ADR-004` to `status: accepted` → run `make index && make check`.

### Phase 1.5 — Logical Skeleton Pre-Scaffold *(Coordinator)*

On `logical-design`, scaffold all Wave 2 `CMP`, `CTR`, and `DOM` files via `make new` with `repos:` (on `CMP`s) and full frontmatter link wiring (`parent`, `exposes`, `consumes`, `governed_by`), run `make index && make validate`, and commit.

### Wave 2 — Vertical Logical Design Streams *(4 Parallel Orca Worktrees)*

Frontend/UI concerns are folded into each vertical stream so every stream owns its full slice end-to-end.

| Worktree (`--name`) | Owned Files | Scope & Deferred Items Answered (`REV-002` + `REV-004`) |
| :--- | :--- | :--- |
| `logical-access-identity` | `CMP-001` (Access, Identity & Pairing — server + gate/pairing/API-token admin UI)<br>`CTR-001` (Google OIDC, `parent: EXT-001`)<br>`CTR-002` (Guest Access, Auth, Pairing & API Token API)<br>`DOM-001` (User Profile & Identity)<br>`DOM-002` (Guest Access Policy, Display Sessions & API Tokens) | OIDC claims/avatar capture, Co-Host allowlist check, Guest Pass/House Code/epoch/Invite Links, display pairing & revocation, Rolling QR Token lifecycle, Co-Host-only `API Token` management UI/API, `read`/`write`/`admin` scope enforcement, `last_used` tracking, and deployment kill switch.<br>**Answers:** `REV-002 [D4]`, `[D6]`; `REV-004 [D1]`, `[D2]`, `[D3]`, `[D4]` (Invite Link TTL), `[D5]`, `[D6]` (House Code rotation guard). |
| `logical-catalog-inventory` | `CMP-002` (Catalog & Inventory — server + mobile-first Catalog Viewer & Co-Host curation UI)<br>`CTR-003` (Catalog Viewer & Search API)<br>`CTR-004` (Co-Host & API Client Catalog/Inventory API)<br>`DOM-003` (Cocktail, Recipe & Photo Gallery)<br>`DOM-004` (Canonical Ingredient, Stocked Bottle & Makeable State) | Normalized recipe specs, photo gallery & Hero Photo invariant, Cocktail delete cascade (`admin` API + Co-Host UI), derived parent stock, pinned-bottle Makeable rules, safe ingredient/bottle deletion (`write`+), brand/spirit/flavor search, `360px` mobile-first Catalog Viewer & unsaved-form preservation on Co-Host session expiry (`NFR-002`).<br>**Answers:** `REV-002 [D1]`, `[D3]`; `REV-004 [D4]` (pagination/filtering), `[D6]` (destructive Cocktail delete guard). |
| `logical-reviews-moderation` | `CMP-003` (Reviews & Moderation — server + guest review form & Co-Host moderation UI)<br>`CTR-005` (Reviews & Moderation API)<br>`DOM-005` (Review & Retained Moderation State) | `1.0–5.0` (`0.5` step) one-per-user-per-cocktail Review lifecycle, retained per-(author, Cocktail) hide state (`REV-002 B1`), Co-Host & `admin` API Client soft-hide/un-hide vs. hard-delete, `admin`-only hidden Review reads, API Token Review-authorship rejection, Aggregate Rating computation, `>=4.0` High-Rater Comment projection, and review display notice UI. |
| `logical-promo-media` | `CMP-004` (Promotion Mode Engine & Display Client)<br>`CTR-006` (Promotion Deck, Check-In & Settings API)<br>`DOM-006` (Promotion Mode Settings & Deck)<br>`CMP-005` (Gated Media & Portable Export)<br>`CTR-007` (Gated Media & Backup Export API) | Promotion Deck assembly, pin/exclude precedence & rotation defaults, TV/tablet display client (preloading, `<=60s` check-in, expired-QR fallback, 12h offline cutoff per `NFR-003`), API Token rejection on Promotion Mode/Rolling QR, Cocktail photo derivative upload/deletion (`write`+) & gated delivery (browser + `API Client`), avatar copy serving, and portable backup export excluding API Token credentials (`NFR-004`).<br>**Answers:** `REV-002 [D2]`, `[D5]`; `REV-004 [D2]` (gated photo delivery to API Clients), `[D4]` (media upload encoding). |

**Wave 2 Gate:** Merge all 4 branches into `logical-design` (conflict-free), reconcile any reported `glossary.md` terms or cross-contract boundary notes, run `make index && make check`.

### Wave 3 — Independent Advisory Reviews & Tier Approval *(4 Parallel Orca Worktrees)*

Use a **different Orca agent** than the Wave 2 authoring agent for independent review:

1. Coordinator pre-scaffolds `REV-005`–`REV-008` on `logical-design` (one per Wave 2 stream, `altitude: logical`, `affects` set to that stream's `CMP`/`CTR`/`DOM`s).
2. Fan out 4 parallel reviewer worktrees (`rev-access`, `rev-catalog`, `rev-reviews`, `rev-promo-media`), each executing `skills/advisory-review.md`:
   - Audit against the `1,000' Logical` rubric, `active` NFRs, `accepted` ADRs, `.hub/project.yaml`, and `glossary.md`.
   - Verify every `REV-002` `[D1]`–`[D6]` and `REV-004` `[D1]`–`[D6]` deferred item is logged as `Answered` (or raised as a `[B#]`/`[G#]` if missed).
   - Apply the v0.2.0 Altitude Filter (defer file paths, story slicing, and test cases to `execution` as `[D#]`).
3. Merge `REV-005`–`REV-008`, dispatch fixes for any `[B#]`/`[G#]` findings, and run Pass 2 review(s) until every `REV` is `status: resolved` with `verdict: approved`.
4. Flip all logical entities to `status: approved` and verify:
   - `make index`
   - `make validate-strict`
   - `make check`
   - `make check-diff BASE=main`
5. Open a PR from `logical-design` → `main` and clean up finished Orca child worktrees.
